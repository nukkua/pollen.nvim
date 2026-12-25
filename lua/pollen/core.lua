-- pollen.core — .http REST client on curl
-- Limits: REST only — no gRPC, websockets, GraphQL, `import`/`run`

local Auth = require("pollen.auth")
local Script = require("pollen.script")
local util = require("pollen.util")
local config = require("pollen.config")
local M = {}

local S = {
  history = {}, idx = 0, view = "body",
  named = {},   -- `### Name` -> { request = {...}, response = {...} } for {{Name.response...}}
  runtime = {}, -- vars set by @env-json-key / @env-header-key / @prompt
  env = "default",
  job = nil, queue = nil,
  filters = {}, -- history entry -> its running jq; not in `job`, `F` works while a request runs
}
local function jar() return vim.fs.normalize(config.get().data_dir) .. "/cookies.txt" end

-- (re)point persisted state at the configured data_dir; setup() calls this again
function M.setup() Script.init(config.get().data_dir) end
M.setup()

---------------------------------------------------------------- parsing

local function is_comment(l) return l:match("^%s*#") or l:match("^%s*//") end

-- split a .http buffer into blocks + document vars (`@k=v`, later wins)
function M.parse_doc(lines)
  local doc = { vars = {}, blocks = {} }
  local cur = { s = 1 }
  for i, l in ipairs(lines) do
    local c = l:byte() -- patterns are slow, most lines start with neither @ nor #
    if c == 64 then
      local k, v = l:match("^@([%w_.-]+)%s*=%s*(.-)%s*$")
      if k then doc.vars[k] = v end
    elseif c == 35 and l:match("^###") then
      cur.e = i - 1
      table.insert(doc.blocks, cur)
      cur = { s = i + 1, name = l:match("^###%s*(.*%S)") }
    end
  end
  cur.e = #lines
  table.insert(doc.blocks, cur)
  return doc
end

-- can `l` be more than body text: a comment, a script, an include, `>> file` or a document var?
local function is_special(l)
  local i, c = 1, l:byte()
  while c == 32 or (c and c >= 9 and c <= 13) do i = i + 1; c = l:byte(i) end
  return c == 35 or c == 47 or c == 60 or c == 62 or c == 64 -- # / < > @
end

-- parse one block into a request (nil when it holds no request line)
function M.parse_block(lines, blk)
  local r = { name = blk.name, line = blk.s, headers = {}, body = {}, pre = {}, post = {},
    meta = { prompt = {}, curl = {}, json_key = {}, header_key = {} } }
  local state, script = "start", nil
  for i = blk.s, blk.e do
    local l = lines[i]
    if state == "body" and not script and not is_special(l) then
      r.body[#r.body + 1] = l
      goto continue
    end
    local mk, mv = l:match("^%s*#%s*@([%w_-]+)%s*(.-)%s*$")
    local sdir, sfile = l:match("^%s*([<>])%s*([^<>%s{]%S*%.js)%s*$")
    if not sfile then sdir, sfile = l:match("^%s*([<>])%s*([^<>%s{]%S*%.lua)%s*$") end
    if script then
      local last = l:match("^(.-)%%}")
      table.insert(script.lines, last or l)
      if last then script.code, script = table.concat(script.lines, "\n"), nil end
    elseif l:match("^%s*[<>]%s*{%%") then
      -- `< {% pre-request %}` / `> {% post-request %}`, inline or multi-line
      local d, rest = l:match("^%s*([<>])%s*{%%(.*)$")
      local s = { lines = {} }
      table.insert(d == "<" and r.pre or r.post, s)
      local inline = rest:match("^(.-)%%}%s*$")
      if inline then s.code = inline else table.insert(s.lines, rest); script = s end
    elseif sfile then
      table.insert(sdir == "<" and r.pre or r.post, { file = sfile })
    elseif mk then
      if mk == "name" then r.name = mv
      elseif mk == "prompt" or mk == "secret" then
        local var, text = mv:match("^(%S+)%s*(.*)$")
        if var then table.insert(r.meta.prompt, { var = var, text = text ~= "" and text or var, secret = mk == "secret" }) end
      elseif mk:match("^curl%-") then
        local flag = "--" .. mk:sub(6)
        table.insert(r.meta.curl, flag)
        if mv ~= "" then table.insert(r.meta.curl, mv) end
      elseif mk == "env-json-key" or mk == "env-header-key" then
        local var, path = mv:match("^(%S+)%s+(.+)$")
        if var then table.insert(mk == "env-json-key" and r.meta.json_key or r.meta.header_key, { var = var, path = path }) end
      elseif mk == "delay" then r.meta.delay = tonumber(mv)
      elseif mk == "jq" then r.meta.jq = mv
      end
    elseif is_comment(l) or l:match("^@[%w_.-]+%s*=") then
      -- comment or document var
    elseif state == "start" then
      if l:match("%S") then
        local t = vim.split(vim.trim(l), "%s+")
        if #t > 1 and t[1]:match("^%u+$") then r.method = table.remove(t, 1) end
        if #t > 1 and t[#t]:match("^HTTP/") then r.version = table.remove(t) end
        r.method, r.url = r.method or "GET", table.concat(t, " ")
        state = "url"
      end
    elseif state == "url" and (l:match("^%s+[/?&]") or l:match("^[?&]")) then
      r.url = r.url .. vim.trim(l) -- multi-line URL
    elseif state ~= "body" and l:match("%S") then
      state = "headers"
      local k, v = l:match("^%s*([^:%s]+)%s*:%s*(.*)$")
      if k then table.insert(r.headers, { k, v }) end
    elseif state ~= "body" then
      state = "body"
    else
      local force, out = l:match("^>>(!?)%s*(.+)$")
      if out then r.out, r.out_force = vim.trim(out), force == "!"
      else table.insert(r.body, l) end
    end
    ::continue::
  end
  if script then script.code = table.concat(script.lines, "\n") end -- unterminated {%
  if not r.url and #r.pre == 0 then return nil end -- url-less block with `< {% %}` = script-only request
  while #r.body > 0 and not r.body[#r.body]:match("%S") do table.remove(r.body) end
  return r
end

---------------------------------------------------------------- variables

local read_json = Auth.read_json

-- http-client(.private).env.json: walk up from the file, closest wins; plus closest .env
local function env_vars(dir)
  local dirs = Auth.dirs(dir)
  local out = {}
  for i = #dirs, 1, -1 do
    local d = dirs[i]
    local f = io.open(d .. "/.env")
    if f then
      for l in f:lines() do
        local k, v = l:match("^%s*([%w_.-]+)%s*=%s*(.-)%s*$")
        if k and not l:match("^%s*#") then out[k] = v:gsub('^"(.*)"$', "%1"):gsub("^'(.*)'$", "%1") end
      end
      f:close()
    end
  end
  for i = #dirs, 1, -1 do
    for _, name in ipairs({ "http-client.env.json", "http-client.private.env.json" }) do
      local t = read_json(dirs[i] .. "/" .. name)
      if t then
        for _, sec in ipairs({ "$shared", S.env }) do
          for k, v in pairs(type(t[sec]) == "table" and t[sec] or {}) do
            if type(v) ~= "table" then out[k] = tostring(v) end
          end
        end
      end
    end
  end
  return out
end

local function json_path(obj, path)
  path = path:gsub("^%$", "")
  for key in path:gmatch("[^%.%[%]'\"]+") do
    if type(obj) ~= "table" then return nil end
    local n = tonumber(key)
    obj = n and obj[n + 1] or obj[key]
  end
  if type(obj) == "table" then return vim.json.encode(obj) end
  return obj ~= nil and tostring(obj) or nil
end

local function header(hs, name)
  for _, h in ipairs(hs) do
    if h[1] == name then return h[2] end
  end
  for _, h in ipairs(hs) do
    if h[1]:lower() == name:lower() then return h[2] end
  end
end

local magic = {
  ["$uuid"] = util.uuid,
  ["$timestamp"] = function() return tostring(os.time()) end,
  ["$date"] = function() return os.date("%Y-%m-%d") end,
  ["$randomInt"] = function() return tostring(util.randint(9999999)) end,
}

-- {{Name.response.body.$.a.b}} / {{Name.response.headers.X}} / {{Name.request.body.$.x}}
local function request_var(key)
  local name, part, kind, rest = key:match("^([^.]+)%.(response)%.(%a+)%.?(.*)$")
  if not name then name, part, kind, rest = key:match("^([^.]+)%.(request)%.(%a+)%.?(.*)$") end
  local n = name and S.named[name]
  if not n then return nil end
  local x = n[part]
  if kind == "headers" then
    return header(x.headers, rest:match("^%[['\"](.-)['\"]%]$") or rest)
  elseif kind == "body" then
    if rest == "" or rest == "*" then return x.body end
    if x.json == nil then -- decode once, not per reference
      local ok, obj = pcall(vim.json.decode, x.body or "")
      x.json = ok and obj
    end
    return x.json and json_path(x.json, rest) or nil
  end
end

local function str(v)
  if type(v) == "table" then return vim.json.encode(v) end
  return v ~= nil and v ~= vim.NIL and tostring(v) or nil
end

local function expander(doc_vars, dir, req_vars)
  req_vars = req_vars or {}
  local env, auths -- loaded lazily, env files may not exist
  local function expand(s, depth)
    if depth > 10 or not s:find("{{", 1, true) then return s end
    return (s:gsub("{{%s*(.-)%s*}}", function(k)
      if magic[k] then return magic[k]() end
      local kind, id = k:match("^%$auth%.(%a+)%(%s*[\"']([^\"']+)[\"']%s*%)$")
      if kind then
        auths = auths or Auth.configs(dir, S.env)
        return Auth.value(auths, kind, id)
      end
      local v = str(req_vars[k]) or doc_vars[k] or S.runtime[k] or str(Script.globals[k]) or request_var(k) or vim.env[k]
      if not v then
        env = env or env_vars(dir)
        v = env[k]
      end
      return v and expand(v, depth + 1) -- unresolved stays as {{k}}
    end))
  end
  return function(s) return expand(s, 0) end
end

-- `Authorization: Basic user:pass` gets encoded; Digest/NTLM/Negotiate/AWS become curl flags.
-- Returns the header value to send, or nil when curl handles it.
local function auth_header(v, req)
  local scheme, rest = v:match("^(%a+)%s*(.-)%s*$")
  scheme = (scheme or ""):lower()
  local function userpass() return rest:find(":", 1, true) and rest or rest:gsub("%s+", ":", 1) end
  if scheme == "basic" and rest:find(":", 1, true) then
    return "Basic " .. vim.base64.encode(rest)
  elseif scheme == "digest" or scheme == "ntlm" then
    table.insert(req.curl, "--" .. scheme)
    req.user = rest ~= "" and userpass() or ":"
  elseif scheme == "negotiate" then
    table.insert(req.curl, "--negotiate")
    req.user = ":"
  elseif scheme == "aws" then
    local t = vim.split(rest, "%s+")
    local o = {}
    for i = 3, #t do
      local k, val = t[i]:match("^(%a+):(.+)$")
      if k then o[k] = val end
    end
    vim.list_extend(req.curl, { "--aws-sigv4", ("aws:amz:%s:%s"):format(o.region or "us-east-1", o.service or "execute-api") })
    req.user = t[1] .. ":" .. (t[2] or "")
    if o.token then table.insert(req.headers, { "x-amz-security-token", o.token }) end
  else
    return v
  end
end

-- resolve vars/includes into what curl needs
local function build(r, doc_vars, dir, req_vars)
  for _, p in ipairs(r.meta.prompt) do
    if not S.runtime[p.var] then
      local fn = p.secret and vim.fn.inputsecret or vim.fn.input
      S.runtime[p.var] = fn(p.text .. ": ")
    end
  end
  local x = expander(doc_vars, dir, req_vars)
  local req = { name = r.name, line = r.line, method = r.method, version = r.version, post = r.post, curl = vim.deepcopy(r.meta.curl), meta = r.meta, headers = {} }
  for _, h in ipairs(r.headers) do
    local k, v = x(h[1]), x(h[2])
    if k:lower() == "authorization" then v = auth_header(v, req) end
    if v then table.insert(req.headers, { k, v }) end
  end
  local url = x(r.url)
  if not url:match("^%a[%w+.-]*://") then
    local host = header(req.headers, "Host") or ""
    url = (host:match("://") and host or ("http://" .. host)):gsub("/$", "") .. (url == "*" and "" or url)
  end
  req.url = url:gsub(" ", "%%20"):gsub('"', "%%22")
  local ct = (header(req.headers, "Content-Type") or ""):lower()
  local urlencoded, multipart = ct:match("x%-www%-form%-urlencoded"), ct:match("multipart")
  local parts = {}
  for _, l in ipairs(r.body) do
    local inc = l:byte() == 60 and l:match("^<%s*(.+)$")
    if inc then
      local p = vim.fs.normalize(x(vim.trim(inc)))
      if not p:match("^/") then p = dir .. "/" .. p end
      local f = io.open(p, "rb")
      if not f then error("cannot read " .. p) end
      local data = f:read("*a")
      f:close()
      -- included text gets variables too; binary (multipart uploads) is sent as-is
      table.insert(parts, multipart and data or x(data))
    else
      parts[#parts + 1] = urlencoded and vim.trim(x(l)) or x(l)
    end
  end
  if #parts > 0 then
    local sep = urlencoded and "" or multipart and "\r\n" or "\n"
    req.body = table.concat(parts, sep)
  end
  if r.out then
    req.out, req.out_force = vim.fs.normalize(x(r.out)), r.out_force
    if not req.out:match("^/") then req.out = dir .. "/" .. req.out end
  end
  return req
end

---------------------------------------------------------------- response UI

-- `"data": { … }  58 lines`, the first line keeps its syntax/treesitter colors
function M.foldtext()
  local lnum = vim.v.foldstart
  local first = vim.fn.getline(lnum)
  local close = first:match("{%s*$") and "}" or first:match("%[%s*$") and "]" or ""
  local n = vim.v.foldend - vim.v.foldstart + 1
  local buf = vim.api.nvim_get_current_buf()
  local ts = vim.treesitter.highlighter.active[buf]
  local caps = {} -- column -> its last capture; one query per line, get_captures_at_pos runs one per column
  if ts then
    ts.tree:for_each_tree(function(tree, ltree)
      local query = vim.treesitter.query.get(ltree:lang(), "highlights")
      if not query then return end
      for id, node in query:iter_captures(tree:root(), buf, lnum - 1, lnum) do
        local r1, c1, r2, c2 = node:range()
        for col = r1 < lnum - 1 and 1 or c1 + 1, r2 > lnum - 1 and #first or c2 do caps[col] = query.captures[id] end
      end
    end)
  end
  local chunks = {}
  for col = 1, #first do
    local hl
    if ts then
      hl = caps[col] and "@" .. caps[col]
    else
      hl = vim.fn.synIDattr(vim.fn.synID(lnum, col, 1), "name")
    end
    hl = (hl and hl ~= "") and hl or "Normal"
    local last = chunks[#chunks]
    if last and last[2] == hl then last[1] = last[1] .. first:sub(col, col)
    else table.insert(chunks, { first:sub(col, col), hl }) end
  end
  table.insert(chunks, { " … " .. close, "Comment" })
  table.insert(chunks, { ("  %d lines"):format(n), "Comment" })
  return chunks
end

local ns = vim.api.nvim_create_namespace("pollen")

local function status_hl(status)
  local c = (status or ""):match(" (%d)%d%d")
  if not c then return status and "DiagnosticInfo" or "DiagnosticError" end -- SCRIPT-only blocks / curl errors
  return c == "2" and "DiagnosticOk" or c == "3" and "DiagnosticWarn" or "DiagnosticError"
end

-- status line + `Name: value`; there is no runtime http syntax, and the "all" view mixes them with the body
local function hl_headers(buf, lines, n)
  for i = 1, n do
    local l, hl = lines[i], { "Identifier", "String" }
    local k = i == 1 and #l or (l:find(":") or 0) - 1
    if i == 1 then hl[1] = status_hl(l) end
    if k > 0 then vim.api.nvim_buf_set_extmark(buf, ns, i - 1, 0, { end_col = k, hl_group = hl[1] }) end
    if k + 1 < #l then vim.api.nvim_buf_set_extmark(buf, ns, i - 1, k + 1, { end_col = #l, hl_group = hl[2] }) end
  end
end
local views = { B = "body", H = "headers", A = "all", V = "verbose", S = "stats", O = "script output", T = "types" }
-- body and all share one buffer, the other views use a second one: a big body keeps its lines and folds
local ui_buf, bufs = nil, {} -- the shown one; view group -> buffer
local shown = {} -- buffer -> what it holds: `body` lines below `nhead` header lines, folded in `win`
local new_buf

-- make the buffer of `group` the shown one, in every window that shows the other
local function swap(group)
  if not bufs[group] or not vim.api.nvim_buf_is_valid(bufs[group]) then bufs[group] = new_buf(group) end
  ui_buf = bufs[group]
  for _, b in pairs(bufs) do
    if b ~= ui_buf and vim.api.nvim_buf_is_valid(b) then
      for _, w in ipairs(vim.fn.win_findbuf(b)) do
        local opts = vim.fn.getwinvar(w, "&") -- a buffer brings its own window options: keep the user's
        vim.api.nvim_win_call(w, function() vim.cmd("keepalt keepjumps buffer! " .. ui_buf) end)
        for k, v in pairs(vim.fn.getwinvar(w, "&")) do
          if v ~= opts[k] and not k:match("^fold") then vim.fn.setwinvar(w, "&" .. k, opts[k]) end
        end
      end
    end
  end
end

-- put `head` + `body` in the buffer. Rewriting and refolding a big body is the slow part, so when
-- it is already there only the lines above it change.
local function write(buf, win, head, body, folds)
  local view = win ~= -1 and vim.api.nvim_win_call(win, vim.fn.winsaveview)
  local old = shown[buf] or {}
  local fresh = old.body ~= body or old.win ~= win
  vim.bo[buf].modifiable = true
  if fresh then
    if win ~= -1 then
      vim.wo[win].foldmethod = "manual"
      vim.api.nvim_win_call(win, function() vim.cmd("normal! zE") end)
    end
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, body)
    if folds and win ~= -1 then
      -- one :fold per object/array, inner ones first (the other way round is quadratic);
      -- a foldexpr calls back into Lua for every line, several times per render
      local cmds = {}
      for i, f in ipairs(folds) do cmds[i] = f[1] .. "," .. f[2] .. "fold" end
      vim.api.nvim_win_call(win, function() vim.api.nvim_exec2(table.concat(cmds, "\n"), {}) end)
    end
  end
  vim.api.nvim_buf_set_lines(buf, 0, fresh and 0 or old.nhead, false, head)
  vim.bo[buf].modifiable = false
  shown[buf] = { body = body, win = win, nhead = #head }
  if view then vim.api.nvim_win_call(win, function() vim.fn.winrestview(view) end) end
end

local function split_response(out)
  local head, body = out:match("^(.-)\r?\n\r?\n(.*)$")
  -- curl -i prints every hop (100 Continue, redirects); keep only the final one
  while body and body:match("^HTTP/%S+ %d") do head, body = body:match("^(.-)\r?\n\r?\n(.*)$") end
  if not head then return out, {}, "" end
  local hs = {}
  local lines = vim.split(head:gsub("\r", ""), "\n")
  for i = 2, #lines do
    local k, v = lines[i]:match("^([^:]+):%s*(.*)$")
    if k then table.insert(hs, { k, v }) end
  end
  return lines[1], hs, body
end

-- TypeScript interfaces of the shown JSON (after the jq filter): ok, lines
local function types_of(e, name)
  local src = e.filtered or e.body
  name = name or e.type_name or "Root"
  local c = e.types
  if not c or c.src ~= src or c.name ~= name then
    c = { src = src, name = name, res = { pcall(require("pollen.typescript").generate, src, name) } }
    e.types = c
  end
  return unpack(c.res)
end

local function render()
  if not ui_buf or not vim.api.nvim_buf_is_valid(ui_buf) then return end
  local e = S.history[S.idx]
  swap(e and not e.pending and not e.error and (S.view == "body" or S.view == "all") and "body" or "other")
  local buf = ui_buf
  local head, lines, folds, ft, nh = {}, {}, nil, "text", 0
  if not e then
    lines = { "No responses" }
  elseif e.pending then
    lines = { "⏳ " .. e.method .. " " .. e.url }
  elseif e.error then
    lines, ft = vim.split(e.error, "\n"), "text"
  else
    local ct = (header(e.headers, "Content-Type") or ""):lower()
    local body = e.filtered or e.body
    if e.filtered then ct = "json" end
    if ct:match("json") or body:match("^%s*[%[{]") then
      ft = "json"
    elseif ct:match("html") then ft = "html"
    elseif ct:match("xml") then ft = "xml" end
    -- pretty-print and split once per body, and only for the views that show it
    if (S.view == "body" or S.view == "all") and e.lines_src ~= body then
      e.lines_src, e.lines, e.folds = body, nil, nil
      if ft == "json" then
        local ok, obj = pcall(vim.json.decode, body)
        if ok and type(obj) == "table" then e.lines, e.folds = require("pollen.json").format(body) end
      end
      e.lines = e.lines or util.split_lines(body)
    end
    if ft == "json" and e.lines_src == body and not e.folds then ft = "text" end -- not JSON after all
    local hl, w = { e.status }, 0
    for _, h in ipairs(e.headers) do w = math.max(w, #h[1]) end
    for _, h in ipairs(e.headers) do table.insert(hl, h[1] .. ":" .. (" "):rep(w - #h[1] + 1) .. h[2]) end
    if S.view == "body" then lines, folds = e.lines, e.folds
    elseif S.view == "headers" then lines, ft, nh = hl, "http", #hl
    elseif S.view == "all" then
      head, lines, folds, nh = hl, e.lines, e.folds, #hl -- keeps the body filetype so the body stays colored
      table.insert(head, "")
    elseif S.view == "verbose" then lines, ft = util.split_lines(e.verbose), "text"
    elseif S.view == "script output" then
      lines, ft = e.script_output and #e.script_output > 0 and e.script_output or { "(no script output)" }, "text"
    elseif S.view == "types" then
      local ok, ts = types_of(e)
      if ok then lines, ft = ts, "typescript" else lines = { "(not a JSON response)" }; ft = "text" end
    else
      local s = e.stats
      lines = { "status:        " .. e.status, ("total:         %d ms"):format(e.ms) }
      for _, k in ipairs({ "time_namelookup", "time_connect", "time_appconnect", "time_starttransfer" }) do
        if s[k] then table.insert(lines, ("%-14s %.1f ms"):format(k:sub(6) .. ":", s[k] * 1000)) end
      end
      table.insert(lines, "size:          " .. (s.size_download or #e.body) .. " B")
      table.insert(lines, "remote:        " .. (s.remote_ip or "?"))
      nh = #lines
    end
  end
  local win = vim.fn.bufwinid(buf)
  vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  write(buf, win, head, lines, folds)
  if vim.bo[buf].filetype ~= ft then vim.bo[buf].filetype = ft end
  hl_headers(buf, #head > 0 and head or lines, nh)
  if win ~= -1 then
    vim.wo[win].foldenable = true
    if ft == "json" then
      -- JSON: open on the top-level keys, everything nested folded. New folds are closed one by one,
      -- only a changed foldlevel resets that
      vim.wo[win].foldmethod, vim.wo[win].foldtext = "manual", "v:lua.require'pollen'.foldtext()"
      vim.wo[win].foldlevel = 0
      vim.wo[win].foldlevel = 1
    else
      -- anything else: fold by indent, only big responses start folded
      vim.wo[win].foldmethod, vim.wo[win].foldtext = "indent", ""
      vim.wo[win].foldlevel = #head + #lines > config.get().fold_above and 2 or 99
    end
    local tabs = {}
    for _, k in ipairs({ "B", "H", "A", "V", "S", "O", "T" }) do
      local active = S.view == views[k]
      table.insert(tabs, (active and "%#TabLineSel#" or "%#TabLine#") .. " " .. views[k] .. " (" .. k .. ") ")
    end
    local info = ""
    if e and not e.pending then
      local size = e.stats and e.stats.size_download or #e.body
      size = size < 1024 and size .. " B" or ("%.1f KB"):format(size / 1024)
      -- `%<` before the url: a narrow window truncates the url, never the status/time
      info = ("%%#Title#  %s %%#%s# %s %%#Comment# %d ms · %s%s  %%<%%#Normal#%s"):format(e.method,
        status_hl(e.status), (e.status or "error"):gsub("^HTTP/%S+ ", ""):gsub("%%", "%%%%"),
        e.ms or 0, size, e.post_pending and " · ⏳ script" or S.filters[e] and " · ⏳ jq" or "", (e.url:gsub("%%", "%%%%")))
    end
    vim.wo[win].winbar = table.concat(tabs) .. info .. ("%=[" .. S.idx .. "/" .. #S.history .. "] ? help")
  end
end

local function cancel()
  S.queue = nil
  for e, job in pairs(S.filters) do
    job:kill("sigterm")
    S.filters[e] = nil
  end
  if S.job then return S.job:kill("sigterm") end
  local e = S.history[S.idx]
  if e and e.pending then -- still waiting on auth
    e.pending, e.error = nil, "Cancelled"
    render()
  end
end

function new_buf(group)
  local buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_name(buf, group == "body" and "pollen://response" or "pollen://response/view")
  vim.bo[buf].bufhidden = "hide"
  vim.bo[buf].undolevels = -1 -- else undo keeps every body ever shown
  vim.bo[buf].shiftwidth = 2 -- indent folds step by the JSON indent
  local function map(lhs, fn, desc) vim.keymap.set("n", lhs, fn, { buffer = buf, desc = desc }) end
  for k, v in pairs(views) do map(k, function() S.view = v; render() end, "Show " .. v) end
  map("]", function() S.idx = math.min(S.idx + 1, #S.history); render() end, "Next response")
  map("[", function() S.idx = math.max(S.idx - 1, math.min(1, #S.history)); render() end, "Previous response")
  map("X", function() S.history, S.idx = {}, 0; render() end, "Clear responses history")
  map("q", function()
    -- last window can't close (E444): swap to the alternate buffer instead
    if not pcall(vim.api.nvim_win_close, 0, false) then
      vim.cmd(vim.fn.buflisted(vim.fn.bufnr("#")) == 1 and "buffer #" or "enew")
    end
  end, "Close")
  map("<C-c>", cancel, "Interrupt requests")
  map("F", function()
    local e = S.history[S.idx]
    if not e or e.pending or e.error then return end
    vim.ui.input({ prompt = "JQ Filter: ", default = e.jq or "." }, function(f)
      if f == nil then return end
      M.jq(e, f, function()
        if S.history[S.idx] ~= e then return end -- moved on while jq ran
        S.view = "body"
        render()
      end)
      if S.filters[e] then render() end
    end)
  end, "Toggle jq filter")
  map("Y", "<cmd>%y +<cr>", "Copy the whole view to the clipboard")
  map("<CR>", function()
    local e = S.history[S.idx]
    if not e or not vim.api.nvim_buf_is_valid(e.buf) then return end
    local w = vim.fn.bufwinid(e.buf)
    if w == -1 then vim.cmd("wincmd p | buffer " .. e.buf) else vim.api.nvim_set_current_win(w) end
    vim.api.nvim_win_set_cursor(0, { e.line, 0 })
  end, "Jump to request")
  map("?", function()
    vim.notify("B body · H headers · A all · V verbose · S stats · O script output · T TypeScript types\nY copy the view to the clipboard · yip copy one block (one interface in T) · F jq filter\nza toggle fold · zR open all · zM close all\n[ ] history · X clear · <CR> jump to request · <C-c> cancel · q close")
  end, "Help")
  return buf
end

local function open_ui()
  if not ui_buf or not vim.api.nvim_buf_is_valid(ui_buf) then swap("body") end
  if vim.fn.bufwinid(ui_buf) == -1 then
    local cur = vim.api.nvim_get_current_win()
    vim.cmd(config.get().split)
    vim.api.nvim_win_set_buf(0, ui_buf)
    vim.api.nvim_set_current_win(cur)
  end
end

---------------------------------------------------------------- sending

-- filter the shown body through jq without blocking (the raw body stays for chaining / >> file).
-- cb() always runs; a filter stopped by <C-c>, a new send or a newer filter leaves `e` as it was
function M.jq(e, filter, cb)
  if S.filters[e] then S.filters[e]:kill("sigterm") end
  S.filters[e] = nil
  if not filter or filter == "" then e.filtered, e.jq = nil, nil; return cb() end
  if vim.fn.executable("jq") == 0 then e.filtered = "jq is not installed"; return cb() end
  local job
  job = vim.system({ "jq", filter }, { text = true, stdin = e.body }, vim.schedule_wrap(function(res)
    if S.filters[e] == job then
      S.filters[e] = nil
      e.filtered, e.jq = res.code == 0 and res.stdout or res.stderr, filter
    end
    cb()
  end))
  S.filters[e] = job
end

-- run scripts one after another without blocking; S.job holds the running node process so
-- <C-c> can kill it. cb(vars, logs, result) once all are done.
local function run_scripts(list, ctx, cb)
  local vars, logs, result, i = {}, {}, nil, 0
  local function nxt()
    i = i + 1
    local sc = list[i]
    if not sc then return cb(vars, logs, result) end
    local job, done
    job = Script.run(sc, ctx, function(v, l, res)
      done = true
      if job and S.job == job then S.job = nil end
      vars = vim.tbl_extend("force", vars, v)
      vim.list_extend(logs, l)
      result = res or result
      nxt()
    end)
    if not done then S.job = job end -- lua scripts finish synchronously
  end
  nxt()
end

local after

local function finish(req, e, res, dir, done)
  local raw = res.stdout or ""
  local stats = {}
  local cut = raw:find("\n__HTTPSTATS__", 1, true)
  if cut then
    stats = select(2, pcall(vim.json.decode, raw:sub(cut + 14))) or {}
    raw = raw:sub(1, cut - 1)
  end
  e.pending, e.verbose, e.stats = nil, res.stderr or "", type(stats) == "table" and stats or {}
  if res.signal ~= 0 then
    e.error = "Cancelled"
    return done(false)
  end
  if res.code ~= 0 and not (res.code == 63 and req.method == "HEAD") then -- 63: see --max-filesize in send_req
    e.error = (res.stderr or ""):match("(curl: [^\n]*)%s*$") or ("curl exited " .. res.code)
    return done(false)
  end
  e.status, e.headers, e.body = split_response(raw)
  if req.name then
    S.named[req.name] = {
      request = { headers = req.headers, body = req.body },
      response = { headers = e.headers, body = e.body },
    }
  end
  if #req.post == 0 then return after(req, e, done) end
  e.post_pending = true
  render()
  run_scripts(req.post, {
    request = req, vars = {}, env = env_vars(dir), dir = dir,
    origin = { file = e.file, name = req.name, line = req.line, host = req.url:match("^%a[%w+.-]*://([^/?#]+)") },
    response = { body = e.body, status = tonumber((e.status or ""):match("^HTTP/%S+ (%d+)")), headers = e.headers },
  }, function(_, l)
    e.post_pending = nil
    e.script_output = vim.list_extend(e.script_output or {}, l)
    after(req, e, done)
  end)
end

-- rest of finish(), after post-request scripts ran
function after(req, e, done)
  local ok, obj = false, nil
  if #req.meta.json_key > 0 then ok, obj = pcall(vim.json.decode, e.body) end
  for _, k in ipairs(req.meta.json_key) do
    S.runtime[k.var] = ok and json_path(obj, k.path) or S.runtime[k.var]
  end
  for _, k in ipairs(req.meta.header_key) do
    S.runtime[k.var] = header(e.headers, k.path) or S.runtime[k.var]
  end
  if req.out then
    if vim.uv.fs_stat(req.out) and not req.out_force then
      vim.notify(req.out .. " exists, not overwriting (use >>!)", vim.log.levels.WARN)
    else
      local f = io.open(req.out, "wb")
      if f then f:write(e.body); f:close() end
    end
  end
  return M.jq(e, req.meta.jq, function() done(true) end)
end

local function send(blocks, buf)
  cancel()
  S.last = { blocks = blocks, buf = buf }
  open_ui()
  local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  local doc = M.parse_doc(lines)
  local dir = vim.fs.dirname(vim.api.nvim_buf_get_name(buf))
  if dir == "." or dir == "" then dir = vim.fn.getcwd() end
  local queue = {}
  for _, b in ipairs(blocks) do
    local r = M.parse_block(lines, b)
    if r then table.insert(queue, r) end
  end
  if #queue == 0 then return vim.notify("No request found", vim.log.levels.WARN) end
  S.queue = queue
  vim.fn.mkdir(vim.fs.dirname(jar()), "p", 448)
  local fd = vim.uv.fs_open(jar(), "a", 384) -- cookies are credentials: 0600, also for jars curl made earlier
  if fd then vim.uv.fs_close(fd); vim.uv.fs_chmod(jar(), 384) end

  local send_one
  local function step()
    if S.queue ~= queue then return end
    local r = table.remove(queue, 1)
    if not r then return end
    local e = { method = r.method or "SCRIPT", url = r.url or r.name or "", buf = buf, file = vim.api.nvim_buf_get_name(buf), line = r.line, pending = true, headers = {}, body = "" }
    table.insert(S.history, e)
    S.idx = #S.history
    render()
    local raw = { r.url }
    for _, h in ipairs(r.headers) do table.insert(raw, h[2]) end
    vim.list_extend(raw, r.body)
    Auth.ensure(Auth.refs(table.concat(raw, "\n")), dir, S.env, function(err)
      if S.queue ~= queue then return end
      if err then
        e.pending, e.error, S.queue = nil, "auth: " .. err, nil
        return render()
      end
      send_one(r, e)
    end)
  end

  local send_req
  function send_one(r, e)
    local t0 = vim.uv.hrtime()
    if #r.pre == 0 then return send_req(r, e, {}, {}, nil, t0) end
    local base = { method = r.method, url = r.url, headers = r.headers, body = table.concat(r.body, "\n") }
    run_scripts(r.pre, { request = base, vars = doc.vars, env = env_vars(dir), dir = dir,
      origin = { file = e.file, name = r.name, line = r.line } }, function(req_vars, logs, result)
      if S.queue ~= queue then -- cancelled (<C-c> or a newer send) while the script ran
        e.pending, e.error, e.script_output = nil, "Cancelled", logs
        return render()
      end
      send_req(r, e, req_vars, logs, result, t0)
    end)
  end

  function send_req(r, e, req_vars, logs, result, t0)
    e.script_output = logs
    if not r.url then
      -- script-only: the script's return value is the body, its logs the fallback
      e.pending, e.status, e.verbose, e.stats = nil, "SCRIPT", "", {}
      e.ms = math.floor((vim.uv.hrtime() - t0) / 1e6)
      e.body = result or table.concat(logs, "\n")
      return M.jq(e, r.meta.jq, function()
        render()
        step()
      end)
    end
    local ok, req = pcall(build, r, doc.vars, dir, req_vars)
    if not ok then
      e.pending, e.error = nil, tostring(req)
      return render()
    end
    e.url = req.url
    render()
    local cmd = { "curl", "-sS", "-v", "-i", "-X", req.method, req.url, "-b", jar(), "-c", jar(), "-w", "\n__HTTPSTATS__%{json}" }
    local v = req.version and req.version:match("HTTP/(.+)")
    if v == "1.1" or v == "1.0" then table.insert(cmd, "--http" .. v)
    elseif v == "2" then table.insert(cmd, "--http2")
    elseif v == "3" then table.insert(cmd, "--http3") end
    -- headers and credentials go through a 0600 config file, not argv (visible in `ps`)
    local cfg = (#req.headers > 0 or req.user) and util.curl_config(req.headers, req.user)
    if cfg then vim.list_extend(cmd, { "-K", cfg }) end
    -- over 1 MB curl asks first (Expect: 100-continue) and waits 1 s for servers that never answer
    if req.body then vim.list_extend(cmd, { "--data-binary", "@-", "--expect100-timeout", "0.05" }) end
    -- `-X HEAD` alone waits for a body that never comes. curl refuses -I with a body: there, stop at the headers (exit 63)
    -- shortcut: still waits when the response has no Content-Length or one of 1, until curl takes -I with a body
    if req.method == "HEAD" then vim.list_extend(cmd, req.body and { "--max-filesize", "1" } or { "-I" }) end
    vim.list_extend(cmd, req.curl)
    local t = vim.uv.hrtime()
    local function go()
      if S.queue ~= queue then -- cancelled (<C-c> or a newer send) during `# @delay`
        if cfg then os.remove(cfg) end
        e.pending, e.error = nil, "Cancelled"
        return render()
      end
      S.job = vim.system(cmd, { text = false, stdin = req.body }, vim.schedule_wrap(function(res)
        if cfg then os.remove(cfg) end
        S.job = nil
        e.ms = math.floor((vim.uv.hrtime() - t) / 1e6)
        finish(req, e, res, dir, function(fine)
          -- step() shows the next request at once: formatting this response first is wasted
          if not (fine and S.queue == queue and queue[1]) then render() end
          if fine then step() elseif S.queue == queue then S.queue = nil end
        end)
      end))
    end
    if r.meta.delay then vim.defer_fn(go, r.meta.delay) else go() end
  end
  step()
end

---------------------------------------------------------------- commands

local function blocks_in(buf, from, to)
  local doc = M.parse_doc(vim.api.nvim_buf_get_lines(buf, 0, -1, false))
  local out = {}
  for _, b in ipairs(doc.blocks) do
    if b.e >= from and b.s - 1 <= to then table.insert(out, b) end
  end
  return out
end

-- send the request under the cursor, the ones in the visual selection, or lines a..b
function M.run(a, b)
  if not a then
    a, b = vim.fn.line("."), vim.fn.line(".")
    if vim.fn.mode():match("^[vV\22]") then
      a, b = math.min(a, vim.fn.line("v")), math.max(a, vim.fn.line("v"))
      vim.api.nvim_feedkeys(vim.keycode("<Esc>"), "nx", false)
    end
  end
  send(blocks_in(vim.api.nvim_get_current_buf(), a, b or a), vim.api.nvim_get_current_buf())
end

function M.run_all()
  local buf = vim.api.nvim_get_current_buf()
  send(blocks_in(buf, 1, vim.api.nvim_buf_line_count(buf)), buf)
end

function M.replay()
  if not S.last or not vim.api.nvim_buf_is_valid(S.last.buf) then
    return vim.notify("Nothing to replay", vim.log.levels.WARN)
  end
  send(S.last.blocks, S.last.buf)
end

-- re-send the request whose script last set global `key` (found by name, else by line)
function M.renew(key)
  local o = Script.origins[key]
  if not o or not o.file or o.file == "" then
    return vim.notify("pollen: no known request sets " .. key .. ", run it once first", vim.log.levels.WARN)
  end
  local buf = vim.fn.bufadd(o.file)
  vim.fn.bufload(buf)
  local blocks = M.parse_doc(vim.api.nvim_buf_get_lines(buf, 0, -1, false)).blocks
  local pick
  for _, b in ipairs(blocks) do
    if o.name and b.name == o.name then pick = b; break end
    if not pick and b.s <= o.line and o.line <= b.e then pick = b end
  end
  if not pick then return vim.notify("pollen: request for " .. key .. " not found in " .. o.file, vim.log.levels.WARN) end
  send({ pick }, buf)
end

-- show the types view, with `name` as the root interface, and copy it to the clipboard
function M.types(name)
  local e = S.history[S.idx]
  if not e or e.pending or e.error then return vim.notify("No response to export", vim.log.levels.WARN) end
  local ok, lines = types_of(e, name)
  if not ok then return vim.notify("pollen: the response is not valid JSON", vim.log.levels.WARN) end
  e.type_name = name or e.type_name
  S.view = "types"
  open_ui()
  render()
  vim.fn.setreg("+", lines, "l")
end

function M.scratchpad()
  vim.cmd("enew")
  vim.bo.buftype, vim.bo.bufhidden, vim.bo.filetype = "nofile", "hide", "http"
  vim.api.nvim_buf_set_lines(0, 0, -1, false, {
    "@MY_TOKEN_NAME=my_token_value", "", "# @name scratchpad", "POST https://httpbin.org/post HTTP/1.1",
    "accept: application/json", "content-type: application/json", "", "{", '  "foo": "bar"', "}",
  })
end

local function buf_dir(buf)
  local dir = vim.fs.dirname(vim.api.nvim_buf_get_name(buf))
  return (dir == "." or dir == "") and vim.fn.getcwd() or dir
end

-- environments from http-client.env.json next to (or above) the current file
function M.set_env(name)
  if name then
    S.env = name
    return vim.notify("pollen env: " .. name)
  end
  local seen, names = {}, {}
  for _, d in ipairs(Auth.dirs(buf_dir(0))) do
    for k in pairs(read_json(d .. "/http-client.env.json") or {}) do
      if not k:match("^%$") and not seen[k] then seen[k] = true; table.insert(names, k) end
    end
  end
  if #names == 0 then return vim.notify("No http-client.env.json found", vim.log.levels.WARN) end
  table.sort(names)
  vim.ui.select(names, { prompt = "pollen env (" .. S.env .. ")" }, function(c) if c then M.set_env(c) end end)
end

function M.clear_globals()
  Script.clear()
  vim.notify("pollen: globals cleared")
end

function M.auth() Auth.manager(buf_dir(0), S.env) end

M._state = S -- for tests
M._t = { parse_doc = M.parse_doc, parse_block = M.parse_block, json_path = json_path, build = build, expander = expander, header = header, env_vars = env_vars }
return M

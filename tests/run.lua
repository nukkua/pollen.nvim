-- nvim -l tests/run.lua  (from the repo root)
vim.opt.rtp:prepend(vim.fn.getcwd())
local data = vim.fn.tempname()
local pollen = require("pollen")
pollen.setup({ data_dir = data })
local t = pollen._t

local fails, n = 0, 0
local function test(name, fn)
  n = n + 1
  local ok, err = pcall(fn)
  if not ok then
    fails = fails + 1
    print("FAIL " .. name .. "\n  " .. tostring(err))
  end
end
local function eq(a, b, msg)
  if not vim.deep_equal(a, b) then error((msg or "") .. "\n  expected: " .. vim.inspect(b) .. "\n  got: " .. vim.inspect(a), 2) end
end

test("setup(): core loads on first use; unknown options are rejected", function()
  local script = vim.fn.tempname() .. ".lua"
  vim.fn.writefile({
    "vim.opt.rtp:prepend(" .. string.format("%q", vim.fn.getcwd()) .. ")",
    "require('pollen').setup({ fold_above = 5 })",
    "print('loaded: ' .. tostring(package.loaded['pollen.core'] ~= nil))",
    "print('opt: ' .. require('pollen.config').get().fold_above)",
    "print('bad: ' .. tostring(pcall(require('pollen').setup, { nope = 1 })))",
  }, script)
  local r = vim.system({ vim.v.progpath, "--clean", "--headless", "-l", script }, { text = true }):wait()
  local out = (r.stdout or "") .. (r.stderr or "") -- headless print goes to stderr
  eq(r.code, 0, out)
  assert(out:find("loaded: false", 1, true), out)
  assert(out:find("opt: 5", 1, true), out)
  assert(out:find("bad: false", 1, true), out)
end)

local doc_lines = {
  "@host = http://x.test", "@id=7", "", "### List", "# @name list", "GET {{host}}/items",
  "  ?page=1", "  &q=a b", "Accept: application/json", "", "### Create", "POST {{host}}/items HTTP/1.1",
  "Content-Type: application/json", "", '{"a":1}', "", "<> out.json", "",
}

test("parse_doc: blocks and document variables", function()
  local d = t.parse_doc(doc_lines)
  eq(d.vars, { host = "http://x.test", id = "7" })
  eq(#d.blocks, 3)
  eq(d.blocks[2].name, "List")
  eq(d.blocks[3].s, 12)
end)

test("parse_block: method, multi-line url, headers, body", function()
  local d = t.parse_doc(doc_lines)
  local r = t.parse_block(doc_lines, d.blocks[2])
  eq({ r.method, r.url, r.name }, { "GET", "{{host}}/items?page=1&q=a b", "list" })
  eq(r.headers, { { "Accept", "application/json" } })
  local c = t.parse_block(doc_lines, d.blocks[3])
  eq({ c.method, c.version }, { "POST", "HTTP/1.1" })
  eq(c.body[1], '{"a":1}')
  assert(t.parse_block({ "# nothing" }, { s = 1, e = 1 }) == nil)
end)

test("parse_block: scripts and meta", function()
  local l = { "# @prompt who Your name", "# @curl-insecure", "# @env-json-key tok $.a.b", "< {%", "client.log(1)", "%}",
    "GET /x", "", "> ./check.js" }
  local r = t.parse_block(l, { s = 1, e = #l })
  eq(r.pre[1].code, "\nclient.log(1)\n")
  eq(r.post[1].file, "./check.js")
  eq(r.meta.curl, { "--insecure" })
  eq(r.meta.json_key[1], { var = "tok", path = "$.a.b" })
  eq(r.meta.prompt[1].var, "who")
end)

test("json_path", function()
  local o = vim.json.decode('{"a":{"b":[10,{"c":"x"}]}}')
  eq(t.json_path(o, "$.a.b[0]"), "10")
  eq(t.json_path(o, "$.a.b[1].c"), "x")
  eq(t.json_path(o, "$.nope.c"), nil)
end)

test("random helpers", function()
  local u = require("pollen.util")
  local a, b = u.uuid(), u.uuid()
  assert(a:match("^%x%x%x%x%x%x%x%x%-%x%x%x%x%-4%x%x%x%-[89ab]%x%x%x%-%x%x%x%x%x%x%x%x%x%x%x%x$"), a)
  assert(a ~= b)
  local s = u.random_string(64, "abc")
  eq(#s, 64)
  assert(not s:find("[^abc]"))
  assert(u.random_string(24, "ABCDEFGHIJKLMNOP") ~= u.random_string(24, "ABCDEFGHIJKLMNOP"))
  for _ = 1, 50 do local v = u.randint(9); assert(v >= 0 and v <= 9) end
end)

test("curl_config escapes quotes and drops newlines", function()
  local p = require("pollen.util").curl_config({ { "X-A", 'q"u\\o\r\nte' }, { "Empty", "" } }, "u:p")
  local got = vim.fn.readfile(p)
  os.remove(p)
  eq(got, { 'header = "X-A: q\\"u\\\\ote"', 'header = "Empty;"', 'user = "u:p"' })
end)

test("expander: vars, nesting, unresolved", function()
  local x = t.expander({ a = "1", b = "{{a}}2" }, vim.fn.getcwd(), {})
  eq(x("{{b}}/{{a}}/{{missing}}"), "12/1/{{missing}}")
  assert(x("{{$uuid}}"):match("^%x+%-"))
end)

test("build: basic auth, relative host, urlencoded body", function()
  local r = t.parse_block({ "POST /p", "Host: h.test:81", "Authorization: Basic al:ice", "Content-Type: application/x-www-form-urlencoded",
    "", "a=1", "&b=2" }, { s = 1, e = 7 })
  local req = t.build(r, {}, vim.fn.getcwd(), {})
  eq(req.url, "http://h.test:81/p")
  eq(t.header(req.headers, "Authorization"), "Basic " .. vim.base64.encode("al:ice"))
  eq(req.body, "a=1&b=2")
  local d = t.build(t.parse_block({ "GET http://z.test/", "Authorization: Digest u p" }, { s = 1, e = 2 }), {}, vim.fn.getcwd(), {})
  eq(d.user, "u:p")
  eq(d.curl, { "--digest" })
  eq(d.headers, {})
end)

test("auth.refs", function()
  eq(require("pollen.auth").refs('{{$auth.token("a")}} x {{ $auth.idToken(\'b\') }} {{$auth.token("a")}}'), { "a", "b" })
end)

local function test_types(gen)
  local body = '{"data":[{"id":"1","user":{"name":"a"},"480w_still":{"url":"x"}},{"id":2,"alt":null,"480w_still":{"url":"y"}}],'
    .. '"tags":[],"meta":{},"preview":{"url":"z"},"mixed":[1,"a"]}'
  eq(gen(body, "giphy response"), {
    "export interface GiphyResponse {", "  data: DataItem[];", "  tags: unknown[];",
    "  meta: Record<string, unknown>;", "  preview: _480wStill;", "  mixed: (string | number)[];", "}", "",
    "export interface DataItem {", "  id: string | number;", "  user?: User;", '  "480w_still": _480wStill;',
    "  alt?: null;", "}", "", "export interface User {", "  name: string;", "}", "",
    "export interface _480wStill {", "  url: string;", "}",
  })
  eq(gen('[{"gifs":{"id":1}}]', "Gifs"), {
    "export type Gifs = Gif[];", "", "export interface Gif {", "  gifs: Gifs2;", "}", "",
    "export interface Gifs2 {", "  id: number;", "}",
  })
  eq(gen("[]", "Root"), { "export type Root = unknown[];" })
  eq(gen('{"a":1,"a":"x","b\\u00e9\\n":[NaN]}', "Root"), { "export interface Root {", "  a: string;", '  "bé\\n": number[];', "}" })
  for _, bad in ipairs({ "", "<html>", "[1,]", '{"a":1} x', '["\\ud800"]', '["a', ("["):rep(1e6) }) do
    assert(not pcall(gen, bad, "Root"), bad:sub(1, 20))
  end
end

local native = require("pollen.native")
test("typescript in Lua: merged arrays, optional keys, shared shapes, custom root", function()
  local ready = native.ready
  native.ready = function() return false end
  local ok, err = pcall(test_types, require("pollen.typescript").generate)
  native.ready = ready
  assert(ok, err)
end)

if vim.fn.executable("cargo") == 1 then
  test("typescript in Rust: compiled in the background, same output", function()
    assert(vim.wait(120000, native.ready, 50), "not compiled")
    test_types(require("pollen.typescript").generate)
  end)
else
  print("SKIP typescript in Rust: no cargo")
end

test("json.format: same layout as an indented encode, order and numbers kept, folds inner first", function()
  local format = require("pollen.json").format
  local lines, folds = format('{"z":[1,{"a":"q\\\\"}],\n "b" : {}, "c":[ ],"d":"x\\",{[:","big":12345678901234567890,"u":"\\u00e9\\/\\n"}')
  eq(lines, { "{", '  "z": [', "    1,", "    {", '      "a": "q\\\\"', "    }", "  ],", '  "b": {},', '  "c": [],',
    '  "d": "x\\",{[:",', '  "big": 12345678901234567890,', '  "u": "é/\\n"', "}" })
  eq(folds, { { 4, 6 }, { 2, 7 }, { 1, 13 } })
  eq((format("[[]]")), { "[", "  []", "]" })
  eq((format('["a\nb"]')), { "[", '  "a\\nb"', "]" }) -- the decoder lets raw newlines through, buffer lines can't
end)

test("split_lines", function()
  local split = require("pollen.util").split_lines
  eq(split("a\r\nb\n\nc\n"), { "a", "b", "", "c", "" })
  eq(split(""), { "" })
end)

test("parse_doc: names; parse_block: special lines inside a body", function()
  eq(t.parse_doc({ "###  a b ", "###", "" }).blocks[2].name, "a b")
  eq(t.parse_doc({ "###", "" }).blocks[2].name, nil)
  local l = { "POST /x", "", "a", "# comment", "  // comment", "@v=1", "  b", "/c", "< ./f", ">> out", "" }
  local r = t.parse_block(l, { s = 1, e = #l })
  eq(r.body, { "a", "  b", "/c", "< ./f" })
  eq(r.out, "out")
end)

-- end to end: a throwaway server on localhost, a real curl
local function serve(handler, keep_open)
  local srv = vim.uv.new_tcp()
  srv:bind("127.0.0.1", 0)
  srv:listen(8, function()
    local c = vim.uv.new_tcp()
    srv:accept(c)
    local buf = ""
    c:read_start(function(_, chunk)
      if not chunk then return c:close() end
      buf = buf .. chunk
      local head, rest = buf:match("^(.-)\r\n\r\n(.*)$")
      if not head then return end
      local len = tonumber(head:lower():match("content%-length: (%d+)")) or 0
      if #rest < len then return end
      local body = handler(head, rest)
      c:write(("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: %d\r\nConnection: close\r\n\r\n%s"):format(#body, head:match("^HEAD ") and "" or body),
        function() if not keep_open then c:close() end end)
    end)
  end)
  return srv, srv:getsockname().port
end

test("send: end to end through curl (headers via -K, body via stdin, named response chaining)", function()
  local seen
  local srv, port = serve(function(head, body)
    seen = { head = head, body = body }
    return vim.json.encode({ token = "abc", n = 1 })
  end)
  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir, "p")
  vim.cmd("edit " .. dir .. "/t.http")
  vim.api.nvim_buf_set_lines(0, 0, -1, false, {
    "### login", "# @name login", ("POST http://127.0.0.1:%d/login"):format(port),
    "Authorization: Bearer s3cret", "Content-Type: application/json", "", '{"u":"x"}',
    "", "### me", ("GET http://127.0.0.1:%d/me"):format(port), "Authorization: Bearer {{login.response.body.$.token}}",
  })
  pollen.run_all()
  local S = pollen._state
  assert(vim.wait(10000, function() return #S.history == 2 and not S.history[2].pending end), "timed out: " .. vim.inspect(S.history))
  srv:close()
  for _, e in ipairs(S.history) do assert(not e.error, e.error) end
  eq(S.history[1].status, "HTTP/1.1 200 OK")
  assert(seen.head:find("Authorization: Bearer abc", 1, true), seen.head) -- 2nd request used the 1st response
  eq(vim.json.decode(S.history[1].body).n, 1)
  local lines = vim.api.nvim_buf_get_lines(vim.fn.bufnr("pollen://response"), 0, -1, false)
  assert(#lines > 0)
  -- "all" view: headers colored by extmarks, body keeps the json filetype
  local rbuf = vim.fn.bufnr("pollen://response")
  vim.api.nvim_buf_call(rbuf, function() vim.cmd("normal A") end)
  eq(vim.bo[rbuf].filetype, "json")
  local marks = vim.api.nvim_buf_get_extmarks(rbuf, vim.api.nvim_create_namespace("pollen"), 0, -1, { details = true })
  eq(marks[1][4].hl_group, "DiagnosticOk")
  eq(marks[2][4].hl_group, "Identifier")
  -- header names padded so values line up; winbar carries the colored status
  local hs = vim.api.nvim_buf_get_lines(rbuf, 1, 3, false)
  eq(hs[1]:find("%S", hs[1]:find(":") + 1), hs[2]:find("%S", hs[2]:find(":") + 1))
  local wb = vim.wo[vim.fn.bufwinid(rbuf)].winbar
  assert(wb:find("%#DiagnosticOk# 200 OK ", 1, true), wb)
  local copied -- fake provider: never touch the real clipboard
  local function copy(l) copied = l end
  local function paste() return { copied or {}, "V" } end
  vim.g.clipboard = { name = "test", copy = { ["+"] = copy, ["*"] = copy }, paste = { ["+"] = paste, ["*"] = paste } }
  vim.api.nvim_buf_call(rbuf, function() pollen.types("Login") end)
  eq(copied[1], "export interface Login {")
  -- shown in the response buffer itself; T keeps the name, Y copies the view
  local wins = #vim.api.nvim_list_wins()
  vim.api.nvim_buf_call(rbuf, function() vim.cmd("normal B") end)
  eq(vim.bo[rbuf].filetype, "json")
  copied = nil
  vim.api.nvim_buf_call(rbuf, function() vim.cmd("normal T") end)
  rbuf = vim.fn.bufnr("pollen://response/view") -- every view but body and all
  eq(vim.bo[rbuf].filetype, "typescript")
  eq(copied, nil)
  vim.api.nvim_buf_call(rbuf, function() vim.cmd("normal Y") end)
  eq(copied[1], "export interface Login {")
  eq(vim.api.nvim_buf_get_lines(rbuf, 0, -1, false)[1], "export interface Login {")
  eq(#vim.api.nvim_list_wins(), wins)
  eq(vim.uv.fs_stat(data .. "/cookies.txt").mode % 512, 384) -- 0600
end)

for name, body in pairs({ ["without a body"] = {}, ["with a body"] = { "", "hello" } }) do
  test("send: HEAD " .. name .. " does not wait for the body Content-Length announces", function()
    local got
    local srv, port = serve(function(_, rest) got = rest; return "{}" end, true)
    vim.cmd("enew!")
    vim.api.nvim_buf_set_lines(0, 0, -1, false, vim.list_extend({ ("HEAD http://127.0.0.1:%d/"):format(port) }, body))
    pollen.run()
    local S = pollen._state
    assert(vim.wait(5000, function() return not S.history[#S.history].pending end), "timed out")
    srv:close()
    local e = S.history[#S.history]
    assert(not e.error, e.error)
    eq({ e.status, e.body, t.header(e.headers, "Content-Length"), got }, { "HTTP/1.1 200 OK", "", "2", body[2] or "" })
  end)
end

test("send: a request cancelled during `# @delay` is not sent", function()
  local hits = 0
  local srv, port = serve(function() hits = hits + 1; return "{}" end)
  local S = pollen._state
  S.history, S.idx = {}, 0
  vim.cmd("enew!")
  local url = ("GET http://127.0.0.1:%d/"):format(port)
  vim.api.nvim_buf_set_lines(0, 0, -1, false, { "# @delay 100", url, "X-A: 1" })
  pollen.run()
  vim.api.nvim_buf_call(vim.fn.bufnr("pollen://response"), function() vim.cmd("normal " .. vim.keycode("<C-c>")) end)
  vim.wait(300)
  eq({ hits, #S.history, S.history[1].error, S.history[1].pending }, { 0, 1, "Cancelled" })
  -- a newer send replaces a waiting one
  pollen.run()
  pollen.run()
  assert(vim.wait(5000, function() return not S.history[3].pending end), "timed out")
  srv:close()
  eq({ hits, S.history[2].error, S.history[3].error }, { 1, "Cancelled" })
  S.history, S.idx = {}, 0
end)

-- the buffer the response window shows: body/all and the other views have one each
local function shown_buf()
  for _, w in ipairs(vim.api.nvim_list_wins()) do
    local b = vim.api.nvim_win_get_buf(w)
    if vim.api.nvim_buf_get_name(b):find("^pollen://response") then return b, w end
  end
end
-- in the window: nvim_buf_call would put the old buffer back after a view switch
local function press(k)
  vim.api.nvim_win_call(select(2, shown_buf()), function() vim.cmd("normal " .. vim.keycode(k)) end)
end

test("run_all: only the last or the failed response is formatted and shown", function()
  local srv, port = serve(function() return '{"n":1}' end)
  local url = "GET http://127.0.0.1:" .. port
  local S = pollen._state
  local function run(lines)
    S.history, S.idx, S.view = {}, 0, "body"
    vim.cmd("enew")
    vim.api.nvim_buf_set_lines(0, 0, -1, false, lines)
    pollen.run_all()
    assert(vim.wait(10000, function() return #S.history == 2 and not S.history[2].pending end), vim.inspect(S.history))
    return vim.api.nvim_buf_get_lines(shown_buf(), 0, -1, false)
  end
  eq(run({ url, "###", url }), { "{", '  "n": 1', "}" })
  eq({ S.history[1].lines, S.history[1].body }, { nil, '{"n":1}' })
  assert(run({ url, "###", "# @curl-bad-flag", url, "###", url })[1]:find("^curl"))
  eq(#S.history, 2) -- stopped at the failure
  srv:close()
end)

test("send: a body over 1 MB does not wait for a 100-continue, the user's own Expect is kept", function()
  local heads = {}
  local srv, port = serve(function(head) heads[#heads + 1] = head; return "{}" end)
  local file = vim.fn.tempname()
  vim.fn.writefile({ ("x"):rep(2 ^ 20) }, file)
  vim.cmd("enew!")
  local url = ("POST http://127.0.0.1:%d/"):format(port)
  vim.api.nvim_buf_set_lines(0, 0, -1, false, { "###", url, "", "< " .. file,
    "###", url, "Expect: 100-continue", "", "small",
    "###", "# @curl-header Expect:", url, "", "< " .. file,
    "###", "# @curl-expect100-timeout 0.6", url, "", "< " .. file })
  local S = pollen._state
  S.history, S.idx = {}, 0
  pollen.run_all()
  assert(vim.wait(10000, function() return #S.history == 4 and not S.history[4].pending end), "timed out: " .. #S.history)
  srv:close()
  local h = S.history
  for _, e in ipairs(h) do assert(not e.error, e.error) end
  assert(h[1].ms < 500, h[1].ms .. " ms")
  assert(heads[2]:find("Expect: 100-continue", 1, true), heads[2])
  assert(not heads[3]:find("Expect", 1, true), heads[3])
  assert(h[4].ms >= 600, h[4].ms .. " ms") -- a longer wait can still be asked for
  S.history, S.idx = {}, 0
end)

test("response view: folds and cursor survive switching between views", function()
  local S = pollen._state
  S.history, S.idx = { { method = "GET", url = "u", buf = 1, line = 1, body = '{"a":{"b":[1]},"c":2}', ms = 1, verbose = "v", stats = {},
    status = "HTTP/1.1 200 OK", headers = { { "Content-Type", "application/json" } } } }, 1
  pollen.types()
  local win = vim.fn.bufwinid("pollen://response/view")
  local buf = vim.fn.winbufnr(win)
  local function press(k)
    vim.api.nvim_win_call(win, function() vim.cmd("normal " .. k) end)
    buf = vim.fn.winbufnr(win)
  end
  local function state()
    return vim.api.nvim_win_call(win, function() return { vim.fn.foldclosed(".") , vim.fn.line("$"), vim.fn.line(".") } end)
  end
  local function closed(l) return vim.api.nvim_win_call(win, function() return { vim.fn.foldclosed(l), vim.fn.foldclosedend(l) } end) end
  press("B")
  eq(closed(1), { -1, -1 })
  eq(closed(3), { 2, 6 })
  eq(state(), { -1, 8, 1 })
  press("A")
  eq(closed(4), { -1, -1 })
  eq(closed(6), { 5, 9 })
  eq(state(), { -1, 11, 1 })
  press("B")
  eq(closed(3), { 2, 6 })
  eq(vim.api.nvim_buf_get_lines(buf, 0, 2, false), { "{", '  "a": {' })
  press("H")
  eq(vim.api.nvim_buf_line_count(buf), 2)
  press("A")
  eq(closed(6), { 5, 9 })
  -- the window is closed and opened again
  vim.api.nvim_win_close(win, true)
  pollen.types()
  win = vim.fn.bufwinid("pollen://response/view")
  press("B")
  eq(closed(3), { 2, 6 })
  -- the body keeps its buffer, text and cursor while another view is shown
  local body, tick = buf, vim.api.nvim_buf_get_changedtick(buf)
  vim.api.nvim_win_set_cursor(win, { 7, 0 })
  local alt = vim.api.nvim_win_call(win, function() return vim.fn.bufnr("#") end)
  vim.api.nvim_set_option_value("wrap", false, { scope = "local", win = win })
  press("H")
  assert(buf ~= body)
  eq(vim.wo[win].wrap, false) -- window options are the user's, not the buffer's
  press("B")
  eq({ buf, vim.api.nvim_buf_line_count(buf), state()[3] }, { body, 8, 7 })
  assert(vim.api.nvim_buf_get_changedtick(buf) - tick <= 1, "body rewritten") -- an empty header write
  eq(closed(3), { 2, 6 })
  eq(vim.api.nvim_win_call(win, function() return vim.fn.bufnr("#") end), alt)
  vim.api.nvim_win_close(win, true)
  S.history, S.idx = {}, 0
end)

test("response view: old bodies are not kept in undo", function()
  local S, global = pollen._state, vim.go.undolevels
  S.history, S.idx = { { method = "GET", url = "u", buf = 1, line = 1, body = '{"a":1}', ms = 1, verbose = "v", stats = {},
    status = "HTTP/1.1 200 OK", headers = { { "Content-Type", "application/json" } } } }, 1
  local function check()
    pollen.types()
    local bufs = {}
    for _, k in ipairs({ "B", "H", "B", "T" }) do
      press(k)
      local buf = shown_buf()
      eq(vim.bo[buf].undolevels, -1)
      eq(#vim.fn.undotree(buf).entries, 0)
      bufs[buf] = true
    end
    return bufs
  end
  for buf in pairs(check()) do vim.api.nvim_buf_delete(buf, { force = true }) end
  eq(vim.tbl_count(check()), 2) -- the recreated buffers too
  eq(vim.go.undolevels, global)
  local http = vim.api.nvim_create_buf(true, false)
  vim.bo[http].filetype = "http"
  eq(vim.bo[http].undolevels, vim.api.nvim_get_option_value("undolevels", { buf = 1 }))
  S.history, S.idx = {}, 0
end)

test("response view: the body is formatted only by the views that show it", function()
  local S = pollen._state
  local e = { method = "GET", url = "u", buf = 1, line = 1, body = '{"a":[1]}', ms = 1, verbose = "v", stats = {},
    status = "HTTP/1.1 200 OK", headers = { { "Content-Type", "application/json" } } }
  S.history, S.idx = { e }, 1
  pollen.types()
  for _, k in ipairs({ "H", "V", "S", "O", "T" }) do
    press(k)
    eq(e.lines, nil, k)
  end
  press("S")
  eq(vim.bo[shown_buf()].filetype, "json")
  press("B")
  eq(vim.api.nvim_buf_get_lines(shown_buf(), 0, -1, false), { "{", '  "a": [', "    1", "  ]", "}" })
  vim.api.nvim_win_close(vim.fn.bufwinid((shown_buf())), true)
  S.history, S.idx = {}, 0
end)

if vim.fn.executable("jq") == 1 then
  test("jq: runs in the background, only the newest result is kept, <C-c> stops it", function()
    local S = pollen._state
    local e = { method = "GET", url = "u", buf = 1, line = 1, body = '{"a":1}', ms = 1, verbose = "", stats = {},
      status = "HTTP/1.1 200 OK", headers = {} }
    S.history, S.idx = { e }, 1
    pollen.types()
    local buf = vim.fn.bufnr("pollen://response")
    local input = vim.ui.input
    local function filter(f)
      vim.ui.input = function(_, cb) cb(f) end
      press("F")
      vim.ui.input = input
    end
    local function idle() assert(vim.wait(5000, function() return not next(S.filters) end, 5), "jq still runs") end
    local endless = "def f: f; f"

    filter(endless)
    local old = S.filters[e]
    assert(old, "F waited for jq")
    filter(".a")
    idle()
    eq({ e.filtered, e.jq, e.body }, { "1\n", ".a", '{"a":1}' })
    eq(vim.api.nvim_buf_get_lines(buf, 0, 1, false), { "1" })
    eq(old:wait(5000).signal, 15) -- the older one was killed
    vim.wait(20)
    eq(e.jq, ".a") -- and its late result ignored

    -- <C-c> keeps the last result
    filter(endless)
    old = S.filters[e]
    press("<C-c>")
    eq(old:wait(5000).signal, 15)
    vim.wait(20)
    eq({ e.filtered, e.jq }, { "1\n", ".a" })

    filter(".[")
    idle()
    assert(e.filtered:find("error", 1, true), e.filtered)
    filter("")
    eq({ e.filtered, e.jq }, {})

    -- history cleared while it runs
    filter("[limit(100000; repeat(1))] | length")
    press("X")
    idle()
    vim.wait(20)
    eq(vim.api.nvim_buf_get_lines(shown_buf(), 0, -1, false), { "No responses" })
    vim.api.nvim_win_close(vim.fn.bufwinid((shown_buf())), true)
  end)

  test("# @jq: done before the next request starts, <C-c> stops the queue, `>>` gets the raw body", function()
    local S = pollen._state
    S.history, S.idx = {}, 0
    local first -- the filtered body of request 1 when request 2 arrived
    local hits = 0
    local srv, port = serve(function(head)
      hits = hits + 1
      if head:find("/two", 1, true) then first = S.history[1].filtered end
      return '{"a":1}'
    end)
    local dir = vim.fn.tempname()
    vim.fn.mkdir(dir, "p")
    vim.cmd("edit " .. dir .. "/jq.http")
    local url = "GET http://127.0.0.1:" .. port
    vim.api.nvim_buf_set_lines(0, 0, -1, false, { "### one", "# @jq .a", url .. "/one", "", ">> ./raw.json", "### two", url .. "/two" })
    pollen.run_all()
    assert(vim.wait(10000, function() return S.history[2] and not S.history[2].pending end, 5), vim.inspect(S.history))
    eq(first, "1\n")
    eq(vim.fn.readfile(dir .. "/raw.json"), { '{"a":1}' })

    S.history, S.idx = {}, 0
    vim.api.nvim_buf_set_lines(0, 0, -1, false, { "### one", "# @jq def f: f; f", url .. "/one", "### two", url .. "/two" })
    pollen.run_all()
    assert(vim.wait(10000, function() return next(S.filters) ~= nil end, 5), "jq never started")
    vim.api.nvim_buf_call(vim.fn.bufnr("pollen://response"), function() vim.cmd("normal " .. vim.keycode("<C-c>")) end)
    vim.wait(200)
    srv:close()
    eq({ #S.history, hits, S.history[1].filtered, next(S.filters) }, { 1, 3 })
    eq(vim.api.nvim_buf_get_lines(vim.fn.bufnr("pollen://response"), 0, 2, false), { "{", '  "a": 1' }) -- the raw body
    S.history, S.idx = {}, 0
  end)
else
  print("SKIP jq: not installed")
end

print(("%d tests, %d failed"):format(n, fails))
os.exit(fails == 0 and 0 or 1)

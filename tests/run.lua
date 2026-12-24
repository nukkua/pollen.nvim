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
local function serve(handler)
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
      c:write(("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: %d\r\nConnection: close\r\n\r\n%s"):format(#body, body),
        function() c:close() end)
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
  eq(vim.bo[rbuf].filetype, "typescript")
  eq(copied, nil)
  vim.api.nvim_buf_call(rbuf, function() vim.cmd("normal Y") end)
  eq(copied[1], "export interface Login {")
  eq(vim.api.nvim_buf_get_lines(rbuf, 0, -1, false)[1], "export interface Login {")
  eq(#vim.api.nvim_list_wins(), wins)
  eq(vim.uv.fs_stat(data .. "/cookies.txt").mode % 512, 384) -- 0600
end)

test("response view: folds and cursor survive switching between views", function()
  local S = pollen._state
  S.history, S.idx = { { method = "GET", url = "u", buf = 1, line = 1, body = '{"a":{"b":[1]},"c":2}', ms = 1, verbose = "v", stats = {},
    status = "HTTP/1.1 200 OK", headers = { { "Content-Type", "application/json" } } } }, 1
  pollen.types()
  local buf = vim.fn.bufnr("pollen://response")
  local win = vim.fn.bufwinid(buf)
  local function press(k) vim.api.nvim_buf_call(buf, function() vim.cmd("normal " .. k) end) end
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
  win = vim.fn.bufwinid(buf)
  press("B")
  eq(closed(3), { 2, 6 })
  vim.api.nvim_win_close(win, true)
  S.history, S.idx = {}, 0
end)

print(("%d tests, %d failed"):format(n, fails))
os.exit(fails == 0 and 0 or 1)

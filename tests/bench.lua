-- nvim --headless --clean -l tests/bench.lua [plugin dir] [--profile]
-- Milliseconds (median) spent in pollen itself on big inputs. Pass a checkout of another commit to compare.
local root = arg[1] and not arg[1]:match("^%-%-") and arg[1] or vim.fn.getcwd()
local profile = vim.tbl_contains(arg, "--profile")
vim.opt.rtp:prepend(vim.fs.normalize(root))
vim.cmd("syntax on | set columns=160 lines=50")
local dir = vim.fn.tempname()
vim.fn.mkdir(dir .. "/a/b/c", "p")

local function bench(name, runs, fn, before)
  local samples, stacks = {}, {}
  if profile then
    require("jit.profile").start("li1", function(th, n)
      local s = require("jit.profile").dumpstack(th, "l\n", 1):gsub("%s+$", "")
      stacks[s] = (stacks[s] or 0) + n
    end)
  end
  for i = 1, runs do
    if before then before(i) end
    collectgarbage()
    local t = vim.uv.hrtime()
    fn(i)
    samples[i] = (vim.uv.hrtime() - t) / 1e6
  end
  if profile then require("jit.profile").stop() end
  table.sort(samples)
  io.write(("%-52s %10.3f ms\n"):format(name, samples[math.ceil(runs / 2)]))
  local keys = vim.tbl_keys(stacks)
  table.sort(keys, function(a, b) return stacks[a] > stacks[b] end)
  for i = 1, math.min(6, #keys) do io.write(("    %6d  %s\n"):format(stacks[keys[i]], keys[i])) end
end

bench("load core", 11, function() require("pollen.core") end, function()
  for k in pairs(package.loaded) do if k:match("^pollen") then package.loaded[k] = nil end end
end)

local pollen = require("pollen")
pollen.setup({ data_dir = dir .. "/data" })
local S, t = pollen._state, pollen._t

-- a big minified response
local items = {}
for i = 1, 6000 do
  items[i] = ('{"id":%d,"name":"item %d","ok":true,"price":%d.5,"user":{"id":%d,"email":"u%d@x.test","tags":["a","b\\"{"]},"none":null,"e":[]}'):format(i, i, i, i, i)
end
local json = '{"token":"abc","data":[' .. table.concat(items, ",") .. "]}"
local text = ("some plain text line\n"):rep(60000)

-- a big .http file
local lines = { "@host = http://x.test" }
for i = 1, 3000 do
  vim.list_extend(lines, { "### req " .. i, "# @name r" .. i, "POST {{host}}/items/" .. i, "Content-Type: application/json", "", "{", '  "a": 1', "}", "" })
end
bench("parse_doc: 27k lines", 21, function() t.parse_doc(lines) end)

local block = { "POST http://x.test/", "Content-Type: application/json", "" }
for i = 1, 20000 do block[#block + 1] = ('  { "id": %d, "name": "some value" },'):format(i) end
local whole = { s = 1, e = #block }
bench("parse_block: 20k line body", 21, function() t.parse_block(block, whole) end)
local big = t.parse_block(block, whole)
bench("build: 20k line body", 21, function() t.build(big, {}, dir, {}) end)

S.named.login = { request = {}, response = { headers = {}, body = json } }
local chained = { "POST http://x.test/", "" }
for _ = 1, 20 do chained[#chained + 1] = "{{login.response.body.$.token}}" end
chained = t.parse_block(chained, { s = 1, e = #chained })
bench("build: 20 refs into a big response", 5, function() t.build(chained, {}, dir, {}) end,
  function() S.named.login.response = { headers = {}, body = json } end)

local cfg = { dev = { Security = { Auth = {} } } }
for i = 1, 20 do cfg.dev.Security.Auth["id" .. i] = { ["Token URL"] = "x", auth_data = { access_token = "tok", expires_at = 9e9 } } end
vim.fn.writefile({ vim.json.encode(cfg) }, dir .. "/http-client.env.json")
S.env = "dev"
local authed = { "POST http://x.test/", "" }
for i = 1, 20 do authed[#authed + 1] = ('{{$auth.token("id%d")}}'):format(i) end
authed = t.parse_block(authed, { s = 1, e = #authed })
bench("build: 20 auth tokens", 11, function() t.build(authed, {}, dir .. "/a/b/c", {}) end)
S.env = "default"

-- the UI, through its own keymaps
local function entry(body, ct)
  return { method = "GET", url = "http://x.test/", buf = 1, line = 1, body = body, ms = 1, verbose = "", stats = {},
    status = "HTTP/1.1 200 OK", headers = { { "Content-Type", ct }, { "X-A", "1" } } }
end
S.history, S.idx = { entry("{}", "application/json") }, 1
vim.g.clipboard = { name = "bench", copy = { ["+"] = function() end, ["*"] = function() end },
  paste = { ["+"] = function() return {} end, ["*"] = function() return {} end } }
pollen.types()
local buf = vim.fn.bufnr("pollen://response")
vim.cmd("wincmd l") -- the response window, whichever buffer it shows
local function key(k)
  vim.api.nvim_feedkeys(k, "mx", false)
  vim.fn.foldclosed(1) -- folds are lazy: count them too
  vim.cmd("redraw!")
end
local function show(body, ct) S.history, S.idx = { entry(body, ct) }, 1 end

local mb = ("%.1f MB"):format(#json / 1e6)
bench("first render: " .. mb .. " JSON", 7, function() key("B") end, function() show(json, "application/json") end)
bench("switch view: headers -> JSON body", 7, function() key("B") end, function() key("H") end)
bench("switch view: JSON body -> all", 7, function() key("A") end, function() key("B") end)
bench("same view again: JSON body", 7, function() key("B") end, function() key("B") end)
bench("types: " .. mb .. " JSON", 7, function() key("T") end, function() key("H"); S.history[1].types = nil end)
bench("types again", 7, function() key("T") end, function() key("H") end)
bench("first render: small JSON", 21, function() key("B") end, function() show('{"a":{"b":[1,2]}}', "application/json") end)
bench("first render: 60k lines of text", 7, function() key("B") end, function() show(text, "text/plain") end)
key("H")
show(json, "application/json")
key("B")
-- a screen full of closed folds; the lua parser ships with nvim and is close enough to a json one
local keys = {}
for i = 1, 200 do keys[i] = ('"some_long_key_%d":{"a":1}'):format(i) end
show('{"data":{' .. table.concat(keys, ",") .. "}}", "application/json")
key("B")
vim.wo.foldlevel = 2
bench("redraw: 48 closed folds, syntax", 21, function() vim.cmd("redraw!") end)
vim.treesitter.start(buf, "lua")
bench("redraw: 48 closed folds, treesitter", 21, function() vim.cmd("redraw!") end)
vim.fn.delete(dir, "rf")
os.exit(0)

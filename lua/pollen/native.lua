-- pollen.native — the Rust version of pollen.typescript (src/lib.rs), compiled in the background on first use
local M = {}
local lib, tried

local function load(path)
  local ok, res = pcall(function()
    local ffi = require("ffi")
    ffi.cdef("const char *pollen_typescript(const char *text, size_t text_len, const char *root, size_t root_len);")
    return ffi.load(path)
  end)
  if ok then lib = res else vim.notify("pollen: using the Lua TypeScript converter: " .. res, vim.log.levels.WARN) end
end

-- whether the library is loaded; the first call loads it, or starts compiling it when it is missing or
-- older than its source
function M.ready()
  if tried then return lib ~= nil end
  tried = true
  local dir = vim.fs.dirname(vim.fs.dirname(vim.fs.dirname(vim.fs.abspath(debug.getinfo(1, "S").source:sub(2)))))
  local name = jit and ({ Windows = "pollen.dll", OSX = "libpollen.dylib" })[jit.os] or "libpollen.so"
  local path = dir .. "/target/release/" .. name
  local built, src = vim.uv.fs_stat(path), vim.uv.fs_stat(dir .. "/src/lib.rs")
  if built and built.mtime.sec >= src.mtime.sec then
    load(path)
  elseif vim.fn.executable("cargo") == 1 then
    vim.system({ "cargo", "build", "--release", "--target-dir", dir .. "/target" }, { cwd = dir, text = true }, vim.schedule_wrap(function(r)
      if r.code == 0 then return load(path) end
      vim.notify("pollen: using the Lua TypeScript converter, cargo build failed\n" .. r.stderr, vim.log.levels.WARN)
    end))
  end
  return lib ~= nil
end

-- same as pollen.typescript's generate; only call it when ready()
function M.generate(text, root)
  local out = lib.pollen_typescript(text, #text, root, #root)
  if out == nil then error("not JSON", 0) end
  return vim.split(require("ffi").string(out), "\n", { plain = true })
end

return M

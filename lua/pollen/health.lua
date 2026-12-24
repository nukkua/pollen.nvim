local M = {}

function M.check()
  local h = vim.health
  local C = require("pollen.config").get()

  h.start("pollen")
  if vim.fn.has("nvim-0.12") == 1 then h.ok("Neovim " .. tostring(vim.version())) else h.error("Neovim 0.12+ is required") end
  if vim.fn.executable("curl") == 0 then
    h.error("curl not found in $PATH")
  else
    local out = vim.system({ "curl", "--version" }, { text = true }):wait().stdout or ""
    local maj, min = out:match("curl (%d+)%.(%d+)")
    if maj and (tonumber(maj) > 7 or tonumber(min) >= 70) then
      h.ok("curl " .. maj .. "." .. min)
    else
      h.error("curl 7.70+ is required (for -w %{json})", { "upgrade curl" })
    end
    if not out:find("HTTP2", 1, true) then h.info("this curl has no HTTP/2: `HTTP/2` request lines will fail") end
    if not out:find("HTTP3", 1, true) then h.info("this curl has no HTTP/3: `HTTP/3` request lines will fail") end
  end

  h.start("pollen: optional tools")
  for tool, why in pairs({
    jq = "the F filter and `# @jq`",
    node = "JavaScript pre/post-request scripts",
    cargo = "faster TypeScript view (compiled on first use)",
    openssl = "JWT client assertions in auth configs",
  }) do
    if vim.fn.executable(tool) == 1 then h.ok(tool .. ": " .. why) else h.info(tool .. " not found: no " .. why) end
  end

  h.start("pollen: data")
  local dir = vim.fs.normalize(C.data_dir)
  h.info("data_dir: " .. dir .. " (cookies, script globals)")
  if vim.fn.isdirectory(dir) == 1 and vim.fn.filewritable(dir) ~= 2 then h.error("data_dir is not writable") end
end

return M

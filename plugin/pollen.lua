if vim.g.loaded_pollen then return end
vim.g.loaded_pollen = true

local subs = {
  send = function(o) require("pollen").run(o.range > 0 and o.line1 or nil, o.range > 0 and o.line2 or nil) end,
  all = function() require("pollen").run_all() end,
  replay = function() require("pollen").replay() end,
  env = function(o) require("pollen").set_env(o.fargs[2]) end,
  types = function(o) require("pollen").types(o.fargs[2]) end,
  scratch = function() require("pollen").scratchpad() end,
  auth = function() require("pollen").auth() end,
  clear = function() require("pollen").clear_globals() end,
}

vim.api.nvim_create_user_command("Pollen", function(o)
  local f = subs[o.fargs[1] or "send"]
  if not f then return vim.notify("pollen: unknown command '" .. o.fargs[1] .. "'", vim.log.levels.ERROR) end
  f(o)
end, {
  nargs = "*", range = true, desc = "Pollen HTTP client",
  complete = function(arg, line)
    if #vim.split(line, "%s+") > 2 then return {} end
    return vim.tbl_filter(function(k) return vim.startswith(k, arg) end, vim.tbl_keys(subs))
  end,
})

-- <CR> sends the request under the cursor (config.send_on_enter, config.filetypes)
vim.api.nvim_create_autocmd("FileType", {
  group = vim.api.nvim_create_augroup("pollen", {}),
  pattern = "*",
  callback = function(ev)
    local c = require("pollen.config").get()
    if c.send_on_enter and vim.tbl_contains(c.filetypes, ev.match) then
      vim.keymap.set({ "n", "v" }, "<CR>", function() require("pollen").run() end, { buffer = ev.buf, desc = "Pollen: send request" })
    end
  end,
})

-- default links so any colorscheme works; yours can override them
local function highlights()
  for name, link in pairs({
    PollenAuthBorder = "FloatBorder", PollenAuthTitle = "Title", PollenAuthKey = "Special",
    PollenAuthId = "Identifier", PollenAuthProject = "Constant", PollenAuthValid = "DiagnosticOk",
    PollenAuthExpired = "DiagnosticError", PollenAuthCursor = "CursorLine",
  }) do
    vim.api.nvim_set_hl(0, name, { link = link, default = true })
  end
end
highlights()
vim.api.nvim_create_autocmd("ColorScheme", { group = "pollen", callback = highlights })

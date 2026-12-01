-- pollen.config — defaults and validation. Cheap: no other pollen module is loaded from here.
local M = {}

local defaults = {
  data_dir = vim.fn.stdpath("data") .. "/pollen", -- cookies.txt, globals.json, origins.json
  split = "botright vsplit",                      -- how the response window opens
  fold_above = 200,                               -- non-JSON responses longer than this start folded
  send_on_enter = true,                           -- <CR> sends the request in http buffers
  filetypes = { "http" },                         -- where send_on_enter applies
}

local cfg = vim.deepcopy(defaults)

function M.get() return cfg end
function M.defaults() return vim.deepcopy(defaults) end

-- options are merged shallowly: a table you pass replaces that entire option
function M.setup(o)
  o = o or {}
  vim.validate("opts", o, "table")
  for k in pairs(o) do
    if defaults[k] == nil then error(("pollen: unknown option '%s'"):format(k), 3) end
  end
  vim.validate("data_dir", o.data_dir, "string", true)
  vim.validate("split", o.split, "string", true)
  vim.validate("fold_above", o.fold_above, "number", true)
  vim.validate("send_on_enter", o.send_on_enter, "boolean", true)
  vim.validate("filetypes", o.filetypes, "table", true)
  cfg = vim.tbl_extend("force", cfg, o)
  return cfg
end

return M

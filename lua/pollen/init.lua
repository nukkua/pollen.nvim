-- pollen — .http REST client on curl. setup() only records options: the client itself
-- (pollen.core) loads on first use, so calling setup() at startup is free.
local M = {}
local config = require("pollen.config")

function M.setup(o)
  config.setup(o)
  if package.loaded["pollen.core"] then require("pollen.core").setup() end
end

return setmetatable(M, { __index = function(_, k) return require("pollen.core")[k] end })

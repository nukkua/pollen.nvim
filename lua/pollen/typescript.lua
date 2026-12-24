-- pollen.typescript — infer TypeScript interfaces from a JSON body
-- src/lib.rs does the same, faster: change both
local M = {}

local function pascal(s)
  local out = s:gsub("[^%w]+", " "):gsub("(%w)(%w*)%s*", function(a, b) return a:upper() .. b end):gsub("%s", "")
  return out:match("^%a") and out or "_" .. out
end

local function singular(name)
  if name:match("ies$") then return (name:gsub("ies$", "y")) end
  if name:match("[^sui]s$") then return name:sub(1, -2) end
  return name .. "Item"
end

-- lines declaring `root` (made PascalCase) and one interface per nested object. Objects of the same
-- array are merged (a key missing in some is optional); identical shapes share one interface.
-- Errors when `text` is not JSON.
function M.generate(text, root)
  local native = require("pollen.native")
  if native.ready() then return native.generate(text, root) end
  local value = vim.json.decode(text)
  root = pascal(root)
  -- decoding loses the key order: follow the first appearance of each key in the text
  local order = require("pollen.json").key_order(text)
  local decls, by_shape, taken = {}, {}, { [root] = true, Record = true }
  local type_of

  local function interface(objs, name, is_root)
    local values, keys = {}, {}
    for _, o in ipairs(objs) do
      for k, v in pairs(o) do
        if not values[k] then values[k] = {}; keys[#keys + 1] = k end
        table.insert(values[k], v)
      end
    end
    if #keys == 0 and not is_root then return "Record<string, unknown>" end
    table.sort(keys, function(a, b)
      local x, y = order[a] or math.huge, order[b] or math.huge
      if x == y then return a < b end
      return x < y
    end)
    local slot = #decls + 1 -- parents are declared before their children
    decls[slot] = {}
    local fields = {}
    for _, k in ipairs(keys) do
      local prop = k:match("^[%a_$][%w_$]*$") or vim.json.encode(k)
      fields[#fields + 1] = ("  %s%s: %s;"):format(prop, #values[k] < #objs and "?" or "", type_of(values[k], pascal(k)))
    end
    local shape = table.concat(fields, "\n")
    if not is_root then
      if by_shape[shape] then return by_shape[shape] end
      local base, i = name, 2
      while taken[name] do name, i = base .. i, i + 1 end
      taken[name], by_shape[shape] = true, name
    end
    decls[slot] = vim.list_extend({ "export interface " .. name .. " {" }, fields)
    vim.list_extend(decls[slot], { "}", "" })
    return name
  end

  -- one type covering every value in `values`
  function type_of(values, name)
    local objs, items, has_list, seen = {}, {}, false, {}
    for _, v in ipairs(values) do
      if type(v) ~= "table" then seen[v == vim.NIL and "null" or type(v)] = true
      elseif vim.islist(v) then has_list = true; vim.list_extend(items, v)
      else objs[#objs + 1] = v end
    end
    local types = {}
    if #objs > 0 then types[1] = interface(objs, name) end
    if has_list then
      local item = #items > 0 and type_of(items, singular(name)) or "unknown"
      types[#types + 1] = (item:find(" | ", 1, true) and "(" .. item .. ")" or item) .. "[]"
    end
    for _, p in ipairs({ "string", "number", "boolean", "null" }) do
      if seen[p] then types[#types + 1] = p end
    end
    return table.concat(types, " | ")
  end

  if type(value) == "table" and not vim.islist(value) then
    interface({ value }, root, true)
  else
    local alias = type_of({ value }, root)
    table.insert(decls, 1, { "export type " .. root .. " = " .. alias .. ";", "" })
  end
  local lines = {}
  for _, d in ipairs(decls) do vim.list_extend(lines, d) end
  lines[#lines] = nil -- trailing blank
  return lines
end

return M

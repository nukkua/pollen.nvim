-- pollen.json — scan JSON text without losing its key order
-- Plain finds and byte loops only: LuaJIT compiles those, patterns it does not.
local M = {}
local byte, find, sub = string.byte, string.find, string.sub

-- index of the quote closing the string that opens at `i`
local function string_end(s, i)
  local j = i
  while true do
    j = find(s, '"', j + 1, true)
    if not j then return #s end
    local k = j - 1
    while byte(s, k) == 92 do k = k - 1 end -- an odd run of backslashes escapes the quote
    if (j - k) % 2 == 1 then return j end
  end
end

local function skip_space(s, i)
  local b = byte(s, i)
  while b == 32 or b == 10 or b == 13 or b == 9 do i = i + 1; b = byte(s, i) end
  return i, b
end

-- `text` (must be valid JSON) as 2-space indented lines, plus one { first, last } line range per
-- multi-line object/array, inner ones first. Numbers are kept as sent; \u and \/ are decoded.
function M.format(text)
  local lines, folds, n = {}, {}, 0
  local indent, opened, depth = { [0] = "" }, {}, 0
  local odd = text:find("\\[u/]") or text:find("%c") -- strings that may need re-encoding
  local ind, key, val = "", "", "" -- the current line, joined once: concatenating step by step is slow
  local i, b = skip_space(text, 1)
  while b do
    local last = i
    if b == 34 then
      last = string_end(text, i)
      val = sub(text, i, last)
      if odd and val:find("[%c\\]") then val = vim.json.encode(vim.json.decode(val)) end
    elseif b == 123 or b == 91 then
      local j, c = skip_space(text, i + 1)
      if c == b + 2 then -- {} or []
        val, last = b == 123 and "{}" or "[]", j
      else
        n, depth = n + 1, depth + 1
        lines[n], opened[depth] = ind .. key .. (b == 123 and "{" or "["), n
        indent[depth] = indent[depth] or ("  "):rep(depth)
        ind, key = indent[depth], ""
      end
    elseif b == 125 or b == 93 then
      n = n + 1
      lines[n] = ind .. key .. val
      folds[#folds + 1] = { opened[depth], n + 1 }
      depth = depth - 1
      ind, key, val = indent[depth], "", b == 125 and "}" or "]"
    elseif b == 44 then
      n = n + 1
      lines[n], key = ind .. key .. val .. ",", ""
    elseif b == 58 then
      key = val .. ": "
    else -- number, true, false, null
      local c = byte(text, i + 1)
      while c and c > 32 and c ~= 44 and c ~= 93 and c ~= 125 do last = last + 1; c = byte(text, last + 1) end
      val = sub(text, i, last)
    end
    i, b = skip_space(text, last + 1)
  end
  lines[n + 1] = ind .. key .. val
  return lines, folds
end

-- key -> rank of its first appearance in `text`
function M.key_order(text)
  local order, n = {}, 0
  local i = find(text, '"', 1, true)
  while i do
    local last = string_end(text, i)
    local j, b = skip_space(text, last + 1)
    if b == 58 then
      local k = sub(text, i + 1, last - 1)
      if not order[k] then n = n + 1; order[k] = n end
    end
    i = find(text, '"', j, true)
  end
  return order
end

return M

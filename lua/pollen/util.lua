-- pollen.util — randomness, curl secrets and line splitting
local uv = vim.uv
local M = {}

-- math.random is never seeded in nvim (same sequence on every start), so anything
-- security-relevant (OAuth state, PKCE verifier, JWT jti) must use the OS CSPRNG
function M.random_string(n, chars)
  local out, m = {}, #chars
  local limit = 256 - 256 % m -- reject the tail so every char is equally likely
  while #out < n do
    local bytes = assert(uv.random(n * 2))
    for i = 1, #bytes do
      if #out == n then break end
      local b = bytes:byte(i)
      if b < limit then out[#out + 1] = chars:sub(b % m + 1, b % m + 1) end
    end
  end
  return table.concat(out)
end

function M.uuid()
  local b = { assert(uv.random(16)):byte(1, 16) }
  b[7], b[9] = b[7] % 16 + 64, b[9] % 64 + 128 -- version 4, variant 10xx
  return ("%02x%02x%02x%02x-%02x%02x-%02x%02x-%02x%02x-%02x%02x%02x%02x%02x%02x"):format(unpack(b))
end

-- split on \n or \r\n; much faster than vim.split with a pattern
function M.split_lines(s)
  if s:find("\r\n", 1, true) then s = s:gsub("\r\n", "\n") end
  local out, n, i = {}, 0, 1
  while true do
    local j = s:find("\n", i, true)
    n = n + 1
    out[n] = s:sub(i, (j or 0) - 1)
    if not j then return out end
    i = j + 1
  end
end

-- integer in 0..max (max < 2^24)
function M.randint(max)
  local a, b, c = assert(uv.random(3)):byte(1, 3)
  return ((a * 256 + b) * 256 + c) % (max + 1)
end

local function quote(s)
  return '"' .. tostring(s):gsub("[\r\n]", ""):gsub('[\\"]', "\\%0") .. '"'
end

-- Write headers ({k, v} pairs) and `user` to a 0600 curl config (`curl -K path`), so tokens and
-- passwords never appear in `ps`. The caller removes the file once curl exits.
function M.curl_config(headers, user)
  local lines = {}
  for _, h in ipairs(headers) do
    lines[#lines + 1] = "header = " .. quote(h[2] == "" and (h[1] .. ";") or (h[1] .. ": " .. h[2]))
  end
  if user then lines[#lines + 1] = "user = " .. quote(user) end
  local p = vim.fn.tempname()
  local fd = assert(uv.fs_open(p, "w", 384)) -- 0600
  uv.fs_write(fd, table.concat(lines, "\n") .. "\n")
  uv.fs_close(fd)
  return p
end

return M

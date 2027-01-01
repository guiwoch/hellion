-- text -> rows no wider than asked. Returns pieces as byte ranges, so colours can be cut the same way.
local M = {}
local byte, find, sub = string.byte, string.find, string.sub
local strwidth = vim.api.nvim_strwidth

-- (a tab is counted from where the string starts, as its place in the row isn't known here)
function M.width(s)
  if not find(s, "[\128-\255\t]") then return #s end
  return find(s, "\t", 1, true) and vim.fn.strdisplaywidth(s) or strwidth(s)
end

-- the most bytes of s[from..to] that fit in w cells, at least one character
local function cut(s, from, to, w)
  local used, i = 0, from
  while i <= to do
    local b = byte(s, i)
    local n = b < 0x80 and 1 or b < 0xE0 and 2 or b < 0xF0 and 3 or 4
    local cw = b < 0x80 and b ~= 9 and 1 or M.width(sub(s, i, i + n - 1))
    if used + cw > w and i > from then break end
    used, i = used + cw, i + n
  end
  return i - 1, used
end

-- out: { from, to, from, to, … }
function M.wrap(s, w)
  local out, n, len = {}, 0, #s
  if w < 1 then w = 1 end
  if not find(s, "[\128-\255\t]") then
    local i = 1
    while len - i + 1 > w do
      local e = i + w -- the cell after the row: a space there is fine too
      while e > i and byte(s, e) ~= 32 do e = e - 1 end
      local nxt
      if e == i then e = i + w - 1 nxt = e + 1 else nxt = e + 1 e = e - 1 end
      while e >= i and byte(s, e) == 32 do e = e - 1 end
      while byte(s, nxt) == 32 do nxt = nxt + 1 end
      out[n + 1], out[n + 2], n = i, e, n + 2
      i = nxt
    end
    if i <= len or n == 0 then out[n + 1], out[n + 2] = i, len end
    return out
  end
  local row, last, used, i = nil, nil, 0, 1
  while i <= len do
    local a, b = find(s, "[^ ]+", i)
    if not a then break end
    local ww = M.width(sub(s, a, b))
    if row and used + (a - last - 1) + ww <= w then
      used, last = used + (a - last - 1) + ww, b
    else
      if row then out[n + 1], out[n + 2], n = row, last, n + 2 end
      while ww > w do
        local e, u = cut(s, a, b, w)
        out[n + 1], out[n + 2], n = a, e, n + 2
        a, ww = e + 1, ww - u
        if a > b then break end
      end
      if a <= b then row, last, used = a, b, ww else row = nil end
    end
    i = b + 1
  end
  if row then out[n + 1], out[n + 2], n = row, last, n + 2 end
  if n == 0 then out[1], out[2] = 1, 0 end
  return out
end

return M

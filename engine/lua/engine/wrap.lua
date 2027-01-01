-- text -> rows no wider than asked. Returns pieces as byte ranges, so colours can be cut the same way.
local M = {}
local byte, find, sub = string.byte, string.find, string.sub
local strwidth = vim.api.nvim_strwidth

-- (a tab is counted from where the string starts, as its place in the row isn't known here)
function M.width(s)
  if not find(s, "[^\32-\126]") then return #s end
  return find(s, "[%z\1-\31\127]") and vim.fn.strdisplaywidth((s:gsub("%z", "\1"))) or strwidth(s)
end

-- the most bytes of s[from..to] that fit in w cells, at least one character (keeping combining marks attached)
local function cut(s, from, to, w)
  local used, i = 0, from
  while i <= to do
    local b = byte(s, i)
    local n = math.min(to - i + 1, b < 0x80 and 1 or b < 0xE0 and 2 or b < 0xF0 and 3 or 4)
    local cw = b > 31 and b < 127 and 1 or M.width(sub(s, i, i + n - 1))
    if used + cw > w and i > from and cw > 0 then break end
    used, i = used + cw, i + n
  end
  return i - 1, used
end

-- out: { from, to, from, to, … }
function M.wrap(s, w)
  local out, n, len = {}, 0, #s
  if w < 1 then w = 1 end
  if not find(s, "[^\32-\126]") then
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
        local e = cut(s, a, b, w)
        out[n + 1], out[n + 2], n = a, e, n + 2
        a = e + 1
        if a > b then break end
        ww = M.width(sub(s, a, b))
      end
      if a <= b then row, last, used = a, b, ww else row = nil end
    end
    i = b + 1
  end
  if row then out[n + 1], out[n + 2], n = row, last, n + 2 end
  if n == 0 then out[1], out[2] = 1, 0 end
  return out
end

-- One line of code in rows of at most w cells, those after the first `further` narrower (they are drawn that much further in):
-- { from, to, … } in bytes, 0-based. It keeps every space, and breaks at one only when that is far enough along.
function M.code(s, w, further)
  if M.width(s) <= w then return { 0, #s } end
  local out, start = {}, 0
  while start < #s do
    local room = math.max(1, start == 0 and w or w - (further or 0))
    local used, pos, space, space_w = 0, start, nil, 0
    while pos < #s do
      local b = byte(s, pos + 1)
      local len = math.min(#s - pos, b < 0x80 and 1 or vim.str_utf_end(s, pos + 1) + 1)
      local cw = b > 31 and b < 127 and 1 or M.width(sub(s, pos + 1, pos + len))
      if used + cw > room and pos > start and cw > 0 then break end
      used, pos = used + cw, pos + len
      if b == 32 then space, space_w = pos, used end
    end
    if pos < #s and space and space_w > room * 0.6 then pos = space end
    out[#out + 1], out[#out + 2] = start, pos
    start = pos
  end
  return out
end

return M

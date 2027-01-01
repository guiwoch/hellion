-- What time does to how rows look: the tints running in one flow (which rows are being coloured, and how far along), and
-- rows fading as a whole.
local motion, theme = require("engine.motion"), require("engine.theme")
local T = {}
T.__index = T

function T.new(flow) return setmetatable({ flow = flow, of = {}, flashes = {}, now = 0 }, T) end
function T:forget(n) self.of[n], self.flashes[n] = nil, nil end

-- the node has other text from this row on, where `was` stood before
function T:grew(n, row, was)
  local name = n.data.motion
  if name == nil then name = motion.when.grow end
  local tint = name and motion.on and motion.tints[name]
  if not tint then return end
  local now, col = self.flow:laid(n).text[row] or "", 0
  while col < #was and was:byte(col + 1) == now:byte(col + 1) do col = col + 1 end
  while col > 0 and (now:byte(col + 1) or 0) >= 0x80 and (now:byte(col + 1) or 0) < 0xC0 do col = col - 1 end
  local t = self.of[n] or {}
  if tint.chain then t = {} end
  self.of[n] = t
  -- what was newer than this place has been written again
  while #t > 0 and (t[#t].row > row or t[#t].row == row and t[#t].col >= col) do table.remove(t) end
  t[#t + 1] = { row = row, col = col, tint = tint, from = self.now }
end

-- the node was laid out as `old` before: what has another colour since then shows it with this tint
function T:flash(n, old, name)
  local tint, L = name and motion.on and motion.tints[name], self.flow:laid(n)
  if not tint or not L then return end
  local at
  for i = 1, math.min(L.n, old.n) do
    local a, b = old.spans[i], L.spans[i]
    if a and b and old.text[i] == L.text[i] then
      for k = 1, math.min(#a, #b), 3 do
        if a[k] == b[k] and a[k + 1] == b[k + 1] and a[k + 2] ~= b[k + 2] then
          at = at or {}
          at[i] = vim.list_extend(at[i] or {}, { b[k], b[k + 1], b[k + 2] })
        end
      end
    end
  end
  if at then self.flashes[n] = { at = at, tint = tint, from = self.now } end
end

-- to this time. Returns the rows to colour again as { { first, last } }, and if any tint is left.
function T:tick(now)
  local out, left = {}, false
  self.now = now
  for n, t in pairs(self.of) do
    local L = self.flow:laid(n)
    if not L then self.of[n] = nil
    else
      local first = math.huge
      for _, f in ipairs(t) do
        local p = math.min(1, (now - f.from) / motion.time(f.tint.ms))
        if p ~= f.p then first = math.min(first, f.row) end
        f.p = p
      end
      while t[1] and t[1].p >= 1 do table.remove(t, 1) end
      if #t == 0 then self.of[n] = nil else left = true end
      if first < math.huge then
        local base = self.flow:first(n)
        out[#out + 1] = { base + first - 1, base + L.n }
      end
    end
  end
  for n, f in pairs(self.flashes) do
    local L = self.flow:laid(n)
    f.p = (now - f.from) / motion.time(f.tint.ms)
    if L then out[#out + 1] = { self.flow:first(n), self.flow:first(n) + L.n } end
    if f.p >= 1 or not L then self.flashes[n] = nil else left = true end
  end
  return out, left
end

-- for a row of a node: { from, to, highlight, … }; to = -1: its end. nil when nothing runs there.
function T:spans(n, i)
  local t, flash = self.of[n], self.flashes[n]
  local out
  if flash and flash.at[i] then
    out = vim.list_extend({}, flash.at[i])
    for k = 3, #out, 3 do out[k] = flash.tint.at(math.min(1, flash.p or 0), out[k]) end
  end
  if not t then return out end
  local row, col = math.huge, 0 -- newest last; each reaches to where the next begins
  for k = #t, 1, -1 do
    local f = t[k]
    if i >= f.row and (i < row or i == row and col > 0) then
      out = out or {}
      vim.list_extend(out, { i == f.row and f.col or 0, i == row and col or -1, f.tint.at(f.p or 0) })
    end
    row, col = f.row, f.col
  end
  return out
end

-- a row's look (see view.lua), its text so far from the page, from byte `from` on. Bands and what is beside it stay.
function T.faded(x, level, from)
  if not level or level >= 1 then return x end
  local behind = x.spans and x.spans[1] == 0 and theme.behind(x.spans[3]) or theme.page()
  local out = { guides = x.guides, len = x.len, spans = { from or 0, -1, theme.shade("EngineText", behind, level) }, over = x.over and {} }
  for k = 1, #(x.spans or {}), 3 do
    local a, b, hl = x.spans[k], x.spans[k + 1], x.spans[k + 2]
    if from and a < from then vim.list_extend(out.spans, { a, math.min(b, from), hl }) a = from end
    if b > a then vim.list_extend(out.spans, { a, b, theme.shade(hl, behind, level) }) end
  end
  for k = 1, #(x.over or {}), 3 do
    local hl = x.over[k + 2]
    vim.list_extend(out.over, { x.over[k], x.over[k + 1], from and (hl or "EngineText") or theme.shade(hl or "EngineText", behind, level) })
  end
  return out
end

-- a row's `over` with its beats as they are now, or nil when it has none; and whether any of them will change
function T.beaten(over, now)
  local out, alive
  for k = 3, #(over or {}), 3 do
    local b = over[k]
    if type(b) == "table" then
      out = out or vim.list_slice(over)
      local beat = motion.beats[b[1]]
      if beat and (motion.on or beat.always) then
        local hl, text, more = beat.at(now * motion.speed, over[k - 1], b[2], now)
        if more ~= false then alive = true end
        out[k], out[k - 1] = hl or b.rest or "EngineText", text or over[k - 1]
      else out[k] = b.rest or "EngineText" end
    end
  end
  return out, alive
end
return T

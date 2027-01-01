-- Between the rows as they are (the flow's) and the rows in the window, while some come or go over time: new
-- ones are held back, those that left stay a little longer. All else passes at once. When nothing moves, both are the same.
--
-- A region is one place where that happens. In the window it has `ghost` rows that are gone from the flow,
-- then `shown` of the n rows the flow has from `at` on; `held` has the others.
local motion = require("engine.motion")
local G = {}
G.__index = G

function G.new() return setmetatable({ regions = {}, acts = {}, next = {}, now = 0, seq = 0, high = 50, out = {} }, G) end

-- a new frame. high: the window's height: more rows than that never come or go one by one
function G:begin(now, high) self.now, self.high, self.acts, self.seq = now, high, {}, self.seq + 1 end

-- What happens together, in one way. how: a move's name, or { rows = name, change = name }. nil: at once.
function G:act(how, kind)
  local name = how
  if type(how) == "table" then name = how[kind] elseif kind ~= "rows" then return nil end
  local move = name and motion.on and motion.moves[name]
  if not move then return nil end
  local key = kind .. "\0" .. name
  local a = self.acts[key]
  if not a then
    a = { move = move, kind = kind, from = self.now - (move.ahead or 0), seq = self.seq, ms = motion.time(move.ms) }
    self.acts[key] = a
  end
  return a
end

local function more(R) return R.ghost - (R.n - R.shown) end -- rows the window has more than the flow
local function put(self, a, b, lines, margins) if b > a or #lines > 0 then self.out[#self.out + 1] = { a, b, lines, margins } end end
local function slice(t, a, b) return vim.list_slice(t, a, b) end

-- where a region begins in the window
local function start(self, R)
  local w = R.at
  for _, x in ipairs(self.regions) do if x == R then return w end w = w + more(x) end
end
-- where a row that is in no region is in the window; and the first region after it
local function window(self, f)
  local w = f
  for i, R in ipairs(self.regions) do
    if R.at + R.n > f or R.at > f then return w, i end
    w = w + more(R)
  end
  return w, #self.regions + 1
end

local function shift(self, from, by) for i = from, #self.regions do self.regions[i].at = self.regions[i].at + by end end
local function index(self, R) for i, x in ipairs(self.regions) do if x == R then return i end end end

local function finish(self, R)
  local w = start(self, R)
  put(self, w, w + R.ghost, {}, {})
  put(self, w + R.shown, w + R.shown, R.held, R.held_margins)
  table.remove(self.regions, index(self, R))
end
function G:finish() while self.regions[1] do finish(self, self.regions[1]) end self.next = {} end

local function hold(R, i, gone, lines, margins) -- change what is held: `gone` rows after the i-th, then lines
  local a, m = R.held, R.held_margins
  if i == 0 and gone == #a then R.held, R.held_margins = lines, margins return end
  local tail, tails = slice(a, i + gone + 1), slice(m, i + gone + 1)
  for k = #a, i + 1, -1 do a[k], m[k] = nil, nil end
  vim.list_extend(a, lines) vim.list_extend(a, tail)
  vim.list_extend(m, margins) vim.list_extend(m, tails)
end

local function region(self, i, at, act)
  local R = { at = at, n = 0, shown = 0, ghost = 0, looks = {}, held = {}, held_margins = {}, act = act, from = act.from, was = 0 }
  local move = act.move
  if move.apart then -- (one after the other, but none waits longer than `wait`)
    local t = self.next[move]
    if t and t >= self.now then R.from = math.min(self.now + motion.time(move.wait), t + motion.time(move.apart)) end
    self.next[move] = R.from
  end
  if move.follows then -- (what is under way right there ends first)
    for _, x in ipairs(self.regions) do
      if x.at <= at and x.at + x.n >= at and x.act.move ~= move then R.from = math.max(R.from, x.from + x.act.ms) end
    end
  end
  table.insert(self.regions, i, R)
  return R
end

-- what is all there already moves no more, where something else is about to
local function settled(self, f, l, but)
  for i = #self.regions, 1, -1 do
    local x = self.regions[i]
    if x ~= but and f < x.at + x.n and l > x.at and x.ghost == 0 and x.shown == x.n then table.remove(self.regions, i) end
  end
end

-- the region a moving splice belongs to. One left from before in the same place goes on from where it is, in the new way.
local function of(self, f, l, act)
  if act.move.apart then return nil end
  local late, over
  for _, R in ipairs(self.regions) do
    if l >= R.at and f <= R.at + R.n then
      if R.act == act then return R end
      if R.act.kind == act.kind and R.act.seq < act.seq and not R.act.move.apart and not act.move.follows then
        local inside = f < R.at + R.n and l > R.at
        if not late or inside and not over then late, over = R, inside end
      end
    end
  end
  if late then
    late.act, late.from, late.was, late.dim = act, act.from, late.shown, late.level
    late.looks = slice(late.looks, 1, late.ghost)
  end
  return late
end

local function leave(self, f, l, act, looks)
  local R = of(self, f, l, act)
  settled(self, f, l, R)
  if R and f < R.at + R.n and l > R.at and not (f == R.at and l == R.at + R.n) then return false end
  if not R then
    for _, x in ipairs(self.regions) do if f < x.at + x.n and l > x.at then return false end end
    local w, i = window(self, f)
    R = region(self, i, f, act)
    R.at = f
    shift(self, i + 1, f - l)
    R.ghost = math.min(#looks, l - f, self.high)
    R.looks = slice(looks, 1, R.ghost)
    put(self, w + R.ghost, w + l - f, {}, {})
    return true
  end
  local i, w = index(self, R), start(self, R)
  if R.n > 0 and f == R.at and l == R.at + R.n then
    local keep = math.min(R.shown, #looks, math.max(0, self.high - R.ghost))
    put(self, w + R.ghost + keep, w + R.ghost + R.shown, {}, {})
    vim.list_extend(R.looks, slice(looks, 1, keep))
    R.ghost, R.n, R.shown, R.was, R.held, R.held_margins = R.ghost + keep, 0, 0, 0, {}, {}
  elseif l == R.at then
    if i > 1 and f < self.regions[i - 1].at + self.regions[i - 1].n then return false end
    local keep = math.min(#looks, l - f, math.max(0, self.high - R.ghost))
    w = w - (l - f)
    put(self, w + keep, w + l - f, {}, {})
    R.looks = vim.list_extend(slice(looks, 1, keep), R.looks)
    R.at, R.ghost = f, R.ghost + keep
  elseif R.shown == 0 and not (self.regions[i + 1] and self.regions[i + 1].at < l) then
    local keep = math.min(#looks, l - f, math.max(0, self.high - R.ghost))
    w = w + R.ghost
    put(self, w + keep, w + l - f, {}, {})
    vim.list_extend(R.looks, slice(looks, 1, keep))
    R.ghost = R.ghost + keep
  else return false end
  shift(self, i + 1, f - l)
  return true
end

local function come(self, f, lines, margins, act)
  local R = of(self, f, f, act)
  if not R then
    for _, x in ipairs(self.regions) do if f > x.at and f < x.at + x.n then return false end end
    local _, i = window(self, f)
    R = region(self, i, f, act)
    R.n, R.held, R.held_margins = #lines, lines, margins
    shift(self, i + 1, #lines)
    return true
  end
  if act.move.back and R.n == 0 and R.ghost > 0 then -- (those that were leaving turn back)
    local w, k = start(self, R), math.min(R.ghost, #lines)
    put(self, w, w + R.ghost, slice(lines, 1, k), slice(margins, 1, k))
    R.looks, R.ghost, R.n, R.shown, R.was = {}, 0, #lines, k, k
    R.held, R.held_margins = slice(lines, k + 1), slice(margins, k + 1)
  elseif f >= R.at + R.shown then
    hold(R, f - R.at - R.shown, 0, lines, margins)
    R.n = R.n + #lines
  else
    local w = start(self, R) + R.ghost + f - R.at
    put(self, w, w, lines, margins)
    R.n, R.shown = R.n + #lines, R.shown + #lines
  end
  shift(self, index(self, R) + 1, #lines)
  return true
end

-- what moves in no way of its own
local function pass(self, f, l, lines, margins)
  local by, k = #lines - (l - f), 1
  while self.regions[k] do
    local R = self.regions[k]
    local a, b = R.at, R.at + R.n
    if R.n > 0 and f < b and l > a or f == l and f > a and f < b then
      if f >= a + R.shown and l <= b then
        hold(R, f - a - R.shown, l - f, lines, margins)
        R.n = R.n + by
        return shift(self, k + 1, by)
      elseif f >= a and l <= a + R.shown then
        local w = start(self, R) + R.ghost + f - a
        put(self, w, w + l - f, lines, margins)
        R.n, R.shown, R.was = R.n + by, R.shown + by, math.max(0, R.was + by)
        return shift(self, k + 1, by)
      end
      finish(self, R)
    elseif R.n == 0 and f < a and l > a then finish(self, R)
    else k = k + 1 end
  end
  local w, i = window(self, f)
  put(self, w, w + l - f, lines, margins)
  shift(self, i, by)
end

-- The flow's splices, in order: { first, last, lines, margins, act, looks }. looks: of the rows that leave.
function G:feed(splices)
  for _, s in ipairs(splices) do
    local f, l, lines, margins, act, looks = s[1], s[2], s[3], s[4], s[5], s[6] or {}
    if act and self.now - act.from >= act.ms and not (act.move.apart and self.now == act.from) then act = nil end
    if act and l > f and not leave(self, f, l, act, looks) then act = nil
    elseif act then l = f end
    if act and #lines > 0 and not come(self, f, lines, margins, act) then act = nil end
    if not act then pass(self, f, l, lines, margins) end
  end
end

-- To this time. Returns the window's splices since the last call, the rows that look different now, and is anything moving.
function G:tick(now)
  local redraw, newest = {}, {}
  self.now = now
  for _, R in ipairs(self.regions) do -- (of those that come apart, one that begins makes the ones before it whole)
    local m = R.act.move
    if m.chain and R.from <= now and (not newest[m] or newest[m].from <= R.from) then newest[m] = R end
  end
  for _, R in ipairs(slice(self.regions, 1)) do
    local m = R.act.move
    local p = (now - R.from) / R.act.ms
    if p >= 1 or m.chain and R.from <= now and newest[m] ~= R and newest[m].from > R.from then
      local w = start(self, R)
      redraw[#redraw + 1] = { w, w + math.min(R.n, self.high) }
      finish(self, R)
    else
      local s = m.at(math.max(0, p), R)
      local w = start(self, R)
      local ghost = math.min(R.ghost, math.floor(#R.looks * s.old + 0.5))
      put(self, w + ghost, w + R.ghost, {}, {})
      R.ghost = ghost
      local most = math.min(R.n, self.high)
      local shown = p < 0 and 0 or math.floor(R.was + (most - R.was) * s.new + 0.5)
      if shown >= most and (s.new >= 1 or most < R.n) then shown = R.n end
      if shown > R.shown then
        local k = shown - R.shown
        put(self, w + ghost + R.shown, w + ghost + R.shown, slice(R.held, 1, k), slice(R.held_margins, 1, k))
        R.held, R.held_margins, R.shown = slice(R.held, k + 1), slice(R.held_margins, k + 1), shown
      end
      R.level, R.tint, R.edge, R.tail = s.level, s.tint, s.edge, s.tail
      if ghost > 0 and R.dim then R.level = (R.level or 1) * R.dim end
      redraw[#redraw + 1] = { w, w + ghost + math.min(R.shown, self.high) }
    end
  end
  local out = self.out
  self.out = {}
  return out, redraw, #self.regions > 0
end

-- places -------------------------------------------------------------------------------

function G:extra() local n = 0 for _, R in ipairs(self.regions) do n = n + more(R) end return n end
function G:is_ghost(w)
  local by = 0
  for _, R in ipairs(self.regions) do
    local a = R.at + by
    if w < a then return false end
    if w < a + R.ghost then return true end
    by = by + more(R)
  end
  return false
end

-- a row of the window -> the flow's. One that is gone: what took its place, or what is before it.
function G:to_flow(w)
  local by = 0
  for _, R in ipairs(self.regions) do
    local a = R.at + by
    if w < a then break end
    if w < a + R.ghost then return R.n > 0 and R.at + math.min(w - a, R.n - 1) or math.max(0, R.at - 1) end
    if w < a + R.ghost + R.shown then return w - by - R.ghost end
    by = by + more(R)
  end
  return w - by
end
-- and back. One held back: what is still in its place, or what is before it.
function G:to_window(f)
  local by = 0
  for _, R in ipairs(self.regions) do
    if f < R.at then break end
    if f < R.at + R.n then
      local i, w = f - R.at, R.at + by
      if i < R.shown then return w + R.ghost + i end
      local there = R.ghost + R.shown
      return there > 0 and w + math.min(i, there - 1) or math.max(0, w - 1)
    end
    by = by + more(R)
  end
  return f + by
end

-- The window's rows a to b-1 in pieces: flow(first row, how many, its row in the window, region, which of it) for
-- those the flow has, gone(look, row in the window, region) for those it has no more.
function G:each(a, b, flow, gone)
  local w, f = 0, 0
  local function piece(n, R, k)
    local from, to = math.max(a, w), math.min(b, w + n)
    if to > from then flow(f + from - w, to - from, from, R, R and k + from - w) end
    w, f = w + n, f + n
  end
  for _, R in ipairs(self.regions) do
    piece(R.at - f)
    for i = 1, R.ghost do if w >= a and w < b then gone(R.looks[i], w, R, i) end w = w + 1 end
    piece(R.shown, R, 1)
    f = R.at + R.n
    if w >= b then return end
  end
  piece(math.huge)
end

return G

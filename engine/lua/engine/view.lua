-- One window on a content: where it looks and what stays still. Reads the window, never writes it.
local levels, text = require("engine.levels"), require("engine.text")
local flow, gate, painter, tinting, input = require("engine.flow"), require("engine.gate"), require("engine.painter"), require("engine.tinting"), require("engine.input")
local api = vim.api
local BEAT = require("engine.motion").BEAT
local V = {}
V.__index = V

-- only what the rows depend on. Numbers, signs, the cursor's line …: whoever opens the window decides
local LOOK = { wrap = false, foldenable = false, list = false, sidescrolloff = 0, smoothscroll = false }

local function width(win, cap)
  local w = api.nvim_win_get_width(win) - vim.fn.getwininfo(win)[1].textoff
  return cap and cap > 0 and math.min(w, cap) or w
end

-- opts: win, follow (stay at the end while the cursor is there), free (the part of the window kept empty below the end, 0), max_width (0: window's), on(action), keys { lhs = action }
function V.new(content, opts)
  local win = opts.win or 0
  if win == 0 then win = api.nvim_get_current_win() end
  local v = setmetatable({ content = content, win = win, follow = opts.follow == true, free = opts.free or 0, max_width = opts.max_width or 0, decorate = opts.decorate }, V)
  v.painter = painter.new(win, function(a, b) return v:look(a, b) end)
  v.buf = v.painter.buf
  for k, x in pairs(LOOK) do api.nvim_set_option_value(k, x, { win = win, scope = "local" }) end
  v.flow = flow.new(content, width(win, v.max_width))
  v.flow.newest_first = v.follow
  v.gate, v.now = gate.new(), 0
  v.flow.act = function(kind) return v.gate:act(content.how, kind) end
  v.flow.looks = function(a, n)
    local out, high = {}, v.gate.high
    v:rows(a, a + math.min(n, high), 0, function(i, x) out[i + 1] = x end)
    for i = 1, math.min(n, high) do out[i] = out[i] or {} end
    return out
  end
  v.tinting = tinting.new(v.flow)
  v.flow.on_grew = function(...) v.tinting:grew(...) end
  v.flow.on_relay = function(n, was)
    v.tinting:forget(n)
    if type(content.how) == "table" then v.tinting:flash(n, was, content.how.change) end
  end
  v.input = input.new(v.buf, function()
    local n, i = v:here()
    local marks = n and v.flow:laid(n).marks
    return v:node(), marks and marks[i], api.nvim_win_get_cursor(v.win)[2]
  end, opts)
  v.levels = levels.new()
  text.attach(v.buf, function(row)
    if v.gate:is_ghost(row) then return {} end
    local n, i = v.flow:at(v.gate:to_flow(row))
    local L = n and v.flow:laid(n)
    if not L then return nil, true end
    local full = i == L.n and v.flow:full(n) or nil
    return L.join and L.join[i], i < 1 or L.text[i] == "", full, i
  end)
  api.nvim_create_autocmd({ "CursorMoved", "WinEnter", "WinLeave", "BufLeave" }, { buffer = v.buf, callback = function(e) v:moved(e.event) end })
  return v
end

function V:alive() return api.nvim_win_is_valid(self.win) and api.nvim_win_get_buf(self.win) == self.buf end
function V:close() self.painter:hide(false) self.flow:close() self.painter:close() end
function V:node()
  return self.levels:node() or (self:here())
end
function V:at_row(row) return self.flow:at(self.gate:to_flow(row)) end
function V:here() return self:at_row(api.nvim_win_get_cursor(self.win)[1] - 1) end
function V:total() return self.flow:total() + self.gate:extra() end
function V:set_decorate(fn) self.decorate = fn self.painter:again() end

-- fn(row, look) for n rows of the flow from a on, the first being row `at`
function V:rows(a, b, at, fn)
  local guides, lit = {}, self.levels and self.levels:node()
  self.flow:each(a, b, function(n, i, r)
    if guides[n] == nil then guides[n] = self.content.guides(n, lit, "EngineLit") or false end
    local L = self.flow:laid(n)
    local look = { spans = L.spans[i], over = tinting.beaten(L.over[i], self.now) or L.over[i], tints = self.tinting:spans(n, i),
      guides = guides[n] or nil, len = #(L.text[i] or "") }
    if self.decorate then self.decorate(n, i, at + r - a, look) end
    fn(at + r - a, look)
  end)
end

-- what the window's rows a to b-1 look like, as plain data for the painter
function V:look(a, b)
  local out = {}
  self.gate:each(a, b, function(f, n, w, R, k)
    self:rows(f, f + n, w, function(r, x)
      if R then
        local i = k + r - w
        x = tinting.faded(x, R.edge and i == R.shown and R.shown < R.n and R.edge or R.level)
        if R.tail and R.looks[i] then x = tinting.faded(x, R.tail, R.looks[i].len) end
        if R.tint and i == 1 then x.tints = { 0, -1, R.tint } end
      end
      out[r] = x
    end)
  end, function(x, w, R, i) out[w] = tinting.faded(x, R.edge and i == R.ghost and R.ghost < #R.looks and R.edge or R.level) end)
  local line, cur = self.beside and out[self.beside], self.beside and self:here()
  if line and line.guides and cur then line.guides = self.content.guides(cur, self.levels:node(), "EngineCursor") end
  return out
end

-- the cursor went somewhere by itself, or a level was selected: the lines beside are lit, one piece of them is the cursor
function V:moved(event)
  local was, lit = self.beside, self.levels:node()
  local cur = api.nvim_win_get_cursor(self.win)
  if cur[1] < self:total() then self.scrolled_up = false end
  local n, i = self:here()
  local inside = self.levels:moved(n, i)
  self.beside = inside and api.nvim_get_current_win() == self.win and event ~= "WinLeave" and event ~= "BufLeave" and cur[1] - 1 or nil
  self.painter:hide(self.beside ~= nil)
  if was ~= self.beside or lit ~= self.levels:node() or not event then self.painter:again() end
end

-- to the next level out. False when there is none, or the cursor isn't at its row's start.
function V:out()
  local n, i = self:here()
  local col = api.nvim_win_get_cursor(self.win)[2]
  if not self.levels:node() and col > 0 or not self.levels:out(n, i, col) then return false end
  self:moved()
  return true
end
-- and in again. False when none is selected, else the ids of what has to be opened for it.
function V:back()
  local shut, from = self.levels:back()
  if not shut then return false end
  if from then self.goal = { id = from.n.id, at = "cursor", i = from.i, col = from.col, keep_shut = #shut > 0 and 2 or nil } end
  self:moved()
  return shut
end

-- to the next (by 1) or the one before (by -1) of the nodes with this `stop`; false when there is none
function V:step(by, stop)
  local here, found, seen = self:here(), nil, false
  if by > 0 and not here then seen = true end
  local function walk(n)
    for _, k in ipairs(n.kids) do
      if self.flow:laid(k) then
        if k == here then seen = true if by < 0 then return true end
        elseif k.data.stop == stop and not k.hidden and (by < 0 or seen) then found = k if by > 0 then return true end end
        if k.open and walk(k) then return true end
      end
    end
  end
  walk(self.content.root)
  if by < 0 and here and here.data.stop == stop and self:row_of(here) < api.nvim_win_get_cursor(self.win)[1] then found = here end
  if not found then return false end
  self.goal = { id = found.id, at = "cursor", i = 1, col = 0 }
  return true
end
function V:row_of(n, i)
  local L = n and not n.gone and self.flow:laid(n)
  if not L then return nil end
  return self.gate:to_window(self.flow:first(n) + math.max(1 - L.above, math.min(i or 1, L.n)) - 1) + 1
end

-- what on screen beats, as one value: another one means it looks different now; and whether it goes on
function V:beats(a, b)
  local rows, now, alive = {}, {}, false
  self.gate:each(a, b, function(f, n, w)
    self.flow:each(f, f + n, function(x, i, r)
      local over = self.flow:laid(x).over[i]
      local o, more = tinting.beaten(over, self.now)
      alive = alive or more
      if o then rows[#rows + 1] = { w + r - f, w + r - f + 1 } now[#now + 1] = table.concat(o, "\0") end
    end)
  end, function() end)
  return rows, now, alive
end

-- before anything changes: what is being looked at --------------------------------

function V:hold(now)
  self.now, self.tinting.now = now, now
  self.gate:begin(now, api.nvim_win_get_height(self.win))
  local cur = api.nvim_win_get_cursor(self.win)
  local total = self:total()
  local h = api.nvim_win_get_height(self.win)
  local top = vim.fn.getwininfo(self.win)[1].topline
  local end_top = math.max(1, total - h + 1 + math.floor(h * self.free))
  if self.last_top and top < self.last_top and top < end_top then self.scrolled_up = true
  elseif top >= end_top or (self.last_line and cur[1] ~= self.last_line and cur[1] >= total) then self.scrolled_up = false end
  self.want_end = self.goal and self.goal.at == "end" or false
  self.at_end = self.follow and ((cur[1] >= total and not self.scrolled_up and not self.goal) or self.want_end)
  if self.at_end then self.goal, self.scrolled_up = nil, false end
  self.flow.newest_first = self.at_end
  local function spot(row)
    local n, i = self.flow:at(self.gate:to_flow(row))
    local L = n and self.flow:laid(n)
    return n and { n = n, i = i, from_end = L.n - i, parents = V.parents(n) }
  end
  self.kept = { top = spot(top - 1), top_row = top, cur = spot(cur[1] - 1), off = cur[1] - top, line = cur[1], col = cur[2] }
end

function V.parents(n) local t = {} while n.parent do t[#t + 1] = n n = n.parent end return t end

-- the row (1-based) a spot is at now. If it is gone: the closest thing around it.
local function find(self, s)
  if not s then return nil end
  for _, n in ipairs(s.parents) do
    local L = not n.gone and self.flow:laid(n)
    if L then return self.gate:to_window(self.flow:first(n) + (n == s.n and math.max(1 - L.above, math.min(s.i, L.n)) or 1) - 1) + 1 end
  end
end

-- 'scrolloff': the rows nvim keeps between the cursor and the window's edge. Where a frame puts both, it has nothing to correct.
local function off(win, h)
  local so = vim.wo[win].scrolloff
  return math.min(so < 0 and vim.go.scrolloff or so, math.floor((h - 1) / 2))
end
local function clear(frame, h, total, so)
  local bottom = frame.top + h - 1
  return math.max(frame.top > 1 and frame.top + so or 1, math.min(frame.line, bottom < total and bottom - so or total))
end

-- after: where the window should look
function V:settle(frame)
  local h, total = api.nvim_win_get_height(self.win), math.max(1, self:total())
  local so = off(self.win, h)
  local k = self.kept
  local g = self.goal
  if g then
    local n = self.content.nodes[g.id]
    local dead, shut = not n or n.gone or n.hidden, false
    if not dead then local p = n.parent while p do if p.hidden then dead = true break elseif not p.open then shut = true break end p = p.parent end end
    if shut and g.keep_shut and g.keep_shut > 0 then g.keep_shut = g.keep_shut - 1
    elseif dead or shut then self.goal = nil end
    local L = not dead and not shut and self.flow:laid(n)
    if L then
      self.goal = nil
      if g.at == "cursor" then -- (only the cursor goes there; the window follows if it must)
        frame.top = math.max(1, math.min(find(self, k.top) or 1, total))
        local i = g.i
        if type(i) == "function" then
          i = 1
          for r = 1, L.n do if g.i((L.marks or {})[r]) then i = r break end end
        end
        frame.line = math.min(total, self.gate:to_window(self.flow:first(n) + math.min(i, L.n) - 1) + 1)
        frame.col, frame.jump = g.col, true
        if g.whole then
          local first = self.gate:to_window(self.flow:first(n)) + 1
          frame.top = math.max(frame.top, math.min(first, first + L.n - h))
        end
        if frame.line < frame.top + so then frame.top = math.max(1, frame.line - so)
        elseif frame.line > frame.top + h - 1 - so then frame.top = math.max(frame.top, math.min(frame.line + so, math.max(total, frame.top + h - 1)) - h + 1) end
        return
      end
      frame.line = math.min(total, self.gate:to_window(self.flow:first(n)) + 1)
      frame.top = g.at == "centre" and frame.line - math.floor(h / 2) or g.at == "bottom" and frame.line - h + 1 or frame.line
      frame.top, frame.col, frame.jump = math.max(1, frame.top), 0, true
      frame.line = clear(frame, h, total, so)
      return
    end
  end
  frame.col = k.col
  if #frame.splices == 0 and not self.want_end and (not self.last_h or h == self.last_h) then
    frame.top, frame.line = k.top_row, k.line
    return
  end
  if self.at_end then
    frame.top, frame.line = math.max(1, total - h + 1 + math.floor(h * self.free)), total
    if total ~= k.line then frame.col, frame.jump = 0, true end
    return
  end
  frame.top = math.max(1, math.min(find(self, k.top) or 1, total))
  local line = find(self, k.cur) or frame.top
  -- the cursor's thing went off the screen: the cursor keeps its place on it instead
  if line < frame.top or line >= frame.top + h then line = frame.top + k.off end
  frame.line = math.max(1, math.min(line, total))
  frame.line = clear(frame, h, total, so)
end

-- look at a node; at: "top" (default), "centre", "bottom"; without a node "end".
-- Done by the next frame that has it: it may not be laid out yet.
function V:aim(id, at) self.goal = { id = id, at = at } end

function V:set_max_width(n) self.max_width = n or 0 end
function V:resized()
  local w = width(self.win, self.max_width)
  if w == self.flow.width then return end
  local top = self.gate:to_flow(vim.fn.getwininfo(self.win)[1].topline - 1)
  self.gate:feed((self.flow:take()))
  self.gate:finish()
  self.flow:resize(w, top, top + api.nvim_win_get_height(self.win))
end

-- One frame: what the window should be, as plain data, then painted.
-- Returns it, is quiet work left, and when something moves: in how many ms it wants the next one.
function V:frame(now, budget)
  self:resized()
  local done = self.flow:work(budget)
  local splices, changed = self.flow:take()
  local recolour, moving = self.tinting:tick(now)
  for _, r in ipairs(changed) do
    local L = self.flow:laid(r[1])
    if L then
      local base = self.flow:first(r[1])
      recolour[#recolour + 1] = { base + r[2] - 1, base + L.n }
    end
  end
  self.gate:feed(splices)
  local out, redraw, passing = self.gate:tick(now)
  for _, r in ipairs(recolour) do redraw[#redraw + 1] = { self.gate:to_window(r[1]), self.gate:to_window(r[2] - 1) + 1 } end
  local frame = { splices = out, recolour = redraw }
  self:settle(frame)
  local a, b = frame.top - 1, frame.top - 1 + api.nvim_win_get_height(self.win)
  if passing then self:look(a, b) end -- (makes the shades it needs: no time for that while nvim draws)
  local rows, beat, alive = self:beats(a, b)
  if not vim.deep_equal(beat, self.beat) then vim.list_extend(redraw, rows) end
  self.beat = beat
  self.painter:paint(frame)
  self.last_top, self.last_line, self.last_h = frame.top, frame.line, api.nvim_win_get_height(self.win)
  return frame, not done, (moving or passing) and 0 or alive and BEAT or nil
end

return V

-- One window on a content: where it looks and what stays still. Reads the window, never writes it.
local flow, painter, tinting, input = require("engine.flow"), require("engine.painter"), require("engine.tinting"), require("engine.input")
local api = vim.api
local V = {}
V.__index = V

-- only what the rows depend on. Numbers, signs, the cursor's line …: whoever opens the window decides
local LOOK = { wrap = false, foldenable = false, list = false, scrolloff = 0, sidescrolloff = 0 }

local function width(win) return api.nvim_win_get_width(win) - vim.fn.getwininfo(win)[1].textoff end

-- opts: win, follow (stay at the end while the cursor is there), free (the part of the window kept empty below the end, 0), on(action), keys { lhs = action }
function V.new(content, opts)
  local win = opts.win or 0
  if win == 0 then win = api.nvim_get_current_win() end
  local v = setmetatable({ content = content, win = win, follow = opts.follow == true, free = opts.free or 0 }, V)
  v.painter = painter.new(win, function(a, b) return v:look(a, b) end)
  v.buf = v.painter.buf
  for k, x in pairs(LOOK) do api.nvim_set_option_value(k, x, { win = win, scope = "local" }) end
  v.flow = flow.new(content, width(win))
  v.flow.newest_first = v.follow
  v.tinting = tinting.new(v.flow)
  v.flow.on_grew = function(...) v.tinting:grew(...) end
  v.flow.on_relay = function(n) v.tinting:forget(n) end
  v.input = input.new(v.buf, function() return v:node() end, opts)
  return v
end

function V:alive() return api.nvim_win_is_valid(self.win) and api.nvim_win_get_buf(self.win) == self.buf end
function V:close() self.flow:close() self.painter:close() end
function V:node() return (self.flow:at(api.nvim_win_get_cursor(self.win)[1] - 1)) end

-- what rows a to b-1 look like, as plain data for the painter
function V:look(a, b)
  local out, guides = {}, {}
  self.flow:each(a, b, function(n, i, r)
    if guides[n] == nil then guides[n] = self.content.guides(n) or false end
    local L = self.flow:laid(n)
    out[r] = { spans = L.spans[i], over = L.over[i], tints = self.tinting:spans(n, i), guides = guides[n] or nil }
  end)
  return out
end

-- before anything changes: what is being looked at --------------------------------

function V:hold()
  local cur = api.nvim_win_get_cursor(self.win)
  local total = self.flow:total()
  self.at_end = self.follow and (cur[1] >= total and not self.goal or self.goal and self.goal.at == "end")
  if self.at_end then self.goal = nil end
  self.flow.newest_first = self.at_end
  local top = vim.fn.getwininfo(self.win)[1].topline
  local function spot(row)
    local n, i = self.flow:at(row)
    local L = n and self.flow:laid(n)
    return n and { n = n, i = i, from_end = L.n - i, parents = V.parents(n) }
  end
  self.kept = { top = spot(top - 1), cur = spot(cur[1] - 1), off = cur[1] - top, line = cur[1], col = cur[2] }
end

function V.parents(n) local t = {} while n.parent do t[#t + 1] = n n = n.parent end return t end

-- the row (1-based) a spot is at now. If it is gone: the closest thing around it.
local function find(self, s)
  if not s then return nil end
  for _, n in ipairs(s.parents) do
    local L = not n.gone and self.flow:laid(n)
    if L then return self.flow:first(n) + (n == s.n and math.min(s.i, L.n) or 1) end
  end
end

-- after: where the window should look
function V:settle(frame)
  local h, total = api.nvim_win_get_height(self.win), math.max(1, self.flow:total())
  local k = self.kept
  local g = self.goal
  if g then
    local n = self.content.nodes[g.id]
    local L = n and self.flow:laid(n)
    if L then
      self.goal = nil
      frame.line = math.min(total, self.flow:first(n) + 1)
      frame.top = g.at == "centre" and frame.line - math.floor(h / 2) or g.at == "bottom" and frame.line - h + 1 or frame.line
      frame.top, frame.col, frame.jump = math.max(1, frame.top), 0, true
      return
    end
  end
  frame.col = k.col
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
end

-- look at a node; at: "top" (default), "centre", "bottom"; without a node "end".
-- Done by the next frame that has it: it may not be laid out yet.
function V:aim(id, at) self.goal = { id = id, at = at } end

function V:resized()
  local w = width(self.win)
  if w == self.flow.width then return end
  local top = vim.fn.getwininfo(self.win)[1].topline - 1
  self.flow:resize(w, top, top + api.nvim_win_get_height(self.win))
end

-- One frame: what the window should be, as plain data, then painted.
-- Returns it, is quiet work left, is anything moving.
function V:frame(now, budget)
  self.tinting.now = now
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
  local frame = { splices = splices, recolour = recolour }
  self:settle(frame)
  self.painter:paint(frame)
  return frame, not done, moving
end

return V

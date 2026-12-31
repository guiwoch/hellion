-- One window on a content: where it looks, what stays still, what a key was pressed on.
local flow, painter, motion = require("engine.flow"), require("engine.painter"), require("engine.motion")
local api = vim.api
local V = {}
V.__index = V

local LOOK = { wrap = false, number = false, relativenumber = false, signcolumn = "no", foldcolumn = "0", foldenable = false,
  list = false, scrolloff = 0, sidescrolloff = 0, cursorline = false, spell = false, statuscolumn = "", winbar = "", colorcolumn = "" }

local function width(win) return api.nvim_win_get_width(win) - vim.fn.getwininfo(win)[1].textoff end

-- opts: win, follow (stay at the end while the cursor is there), on(action), keys { lhs = action }
function V.new(doc, opts)
  local win = opts.win or 0
  if win == 0 then win = api.nvim_get_current_win() end
  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].undolevels, vim.bo[buf].modifiable, vim.bo[buf].bufhidden = -1, false, "wipe"
  api.nvim_win_set_buf(win, buf)
  for k, x in pairs(LOOK) do api.nvim_set_option_value(k, x, { win = win, scope = "local" }) end
  local v = setmetatable({ doc = doc, win = win, buf = buf, opts = opts, tints = {}, empty = true, rows = 0, mapped = {} }, V)
  v.flow = flow.new(doc.content, width(win))
  v.flow.newest_first = opts.follow == true
  v.flow.on_grew = function(n, row, was) v:grew(n, row, was) end
  v.flow.on_relay = function(n) v.tints[n] = nil end
  painter.watch(v)
  for lhs in pairs(opts.keys or {}) do v:map(lhs) end
  return v
end

function V:alive() return api.nvim_win_is_valid(self.win) and api.nvim_win_get_buf(self.win) == self.buf end

function V:close()
  self.flow:close()
  painter.forget(self)
end

-- before anything changes: what is being looked at --------------------------------

function V:hold()
  local cur = api.nvim_win_get_cursor(self.win)
  local total = self.flow:total()
  self.at_end = self.opts.follow == true and cur[1] >= total and not self.goal
  self.flow.newest_first = self.at_end
  local top = vim.fn.getwininfo(self.win)[1].topline
  local function spot(row)
    local n, i = self.flow:at(row)
    local L = n and self.flow:laid(n)
    return n and { n = n, i = i, from_end = L.n - i, parents = V.parents(n) }
  end
  self.kept = { top = spot(top - 1), cur = spot(cur[1] - 1), off = cur[1] - top, col = cur[2] }
end

function V.parents(n) local t = {} while n.parent do t[#t + 1] = n n = n.parent end return t end

-- the row (1-based) a spot is at now. If it is gone: the closest thing around it.
local function find(self, s)
  if not s then return nil end
  for _, n in ipairs(s.parents) do
    local L = not n.gone and self.flow:laid(n)
    if L then return self.flow:row(n) + L.above + (n == s.n and math.min(s.i, L.n) or 1) end
  end
end

-- after: where the window should look
function V:settle(frame)
  local h, total = api.nvim_win_get_height(self.win), math.max(1, self.flow:total())
  local k = self.kept
  local g = self.goal
  if g then
    local n = self.doc.content.nodes[g.id]
    local L = n and self.flow:laid(n)
    if L then
      self.goal = nil
      frame.line = math.min(total, self.flow:row(n) + L.above + 1)
      frame.top = g.at == "centre" and frame.line - math.floor(h / 2) or g.at == "bottom" and frame.line - h + 1 or frame.line
      frame.top, frame.col = math.max(1, frame.top), 0
      return
    end
  end
  frame.col = k.col
  if self.at_end then frame.top, frame.line = math.max(1, total - h + 1), total return end
  frame.top = math.max(1, math.min(find(self, k.top) or 1, total))
  local line = find(self, k.cur) or frame.top
  -- the cursor's thing went off the screen: the cursor keeps its place on it instead
  if line < frame.top or line >= frame.top + h then line = frame.top + k.off end
  frame.line = math.max(1, math.min(line, total))
end

-- look at a node; at: "top" (default), "centre", "bottom". Waits for it if it isn't laid out yet.
function V:reveal(id, at) self.goal = { id = id, at = at } self.doc:wake() end
function V:to_end()
  self.goal = nil
  api.nvim_win_set_cursor(self.win, { math.max(1, self.rows), 0 })
  self.doc:wake()
end

function V:resized()
  local w = width(self.win)
  if w == self.flow.width then return end
  local top = vim.fn.getwininfo(self.win)[1].topline - 1
  self.flow:resize(w, top, top + api.nvim_win_get_height(self.win))
end

-- motion ---------------------------------------------------------------------------

function V:grew(n, row, was)
  local name = n.data.motion
  if name == nil then name = motion.when.grow end
  local tint = name and motion.tints[name]
  if not tint then return end
  local now, col = self.flow:laid(n).text[row] or "", 0
  while col < #was and was:byte(col + 1) == now:byte(col + 1) do col = col + 1 end
  while col > 0 and (now:byte(col + 1) or 0) >= 0x80 and (now:byte(col + 1) or 0) < 0xC0 do col = col - 1 end
  local t = self.tints[n] or {}
  self.tints[n] = t
  -- what was newer than this place has been written again
  while #t > 0 and (t[#t].row > row or t[#t].row == row and t[#t].col >= col) do table.remove(t) end
  t[#t + 1] = { row = row, col = col, tint = tint, from = self.doc.now }
end

-- moves tints on; the rows to colour again go into the frame. True while any is left.
local function tick(self, frame, now)
  local left = false
  for n, t in pairs(self.tints) do
    local L = self.flow:laid(n)
    if not L then self.tints[n] = nil
    else
      local first = math.huge
      for _, f in ipairs(t) do
        local p = math.min(1, (now - f.from) / f.tint.ms)
        if p ~= f.p then first = math.min(first, f.row) end
        f.p = p
      end
      while t[1] and t[1].p >= 1 do table.remove(t, 1) end
      if #t == 0 then self.tints[n] = nil else left = true end
      if first < math.huge then
        local base = self.flow:row(n) + L.above
        frame.recolour[#frame.recolour + 1] = { base + first - 1, base + L.n }
      end
    end
  end
  return left
end

-- one frame: what the window should be, as data, then painted. Returns it, and if more is to come.
function V:frame(now, budget)
  if api.nvim_win_is_valid(self.win) then self:resized() end
  local done = self.flow:work(budget)
  local frame = { recolour = {} }
  local splices, recolour = self.flow:take()
  frame.splices = splices
  for _, r in ipairs(recolour) do
    local L = self.flow:laid(r[1])
    if L then
      local base = self.flow:row(r[1]) + L.above
      frame.recolour[#frame.recolour + 1] = { base + r[2] - 1, base + L.n }
    end
  end
  local moving = tick(self, frame, now)
  self:settle(frame)
  painter.paint(self, frame)
  return frame, not done, moving
end

-- keys: never acts, only tells ---------------------------------------------------------

function V:node() return (self.flow:at(api.nvim_win_get_cursor(self.win)[1] - 1)) end

function V:press(lhs)
  local n, action = self:node(), nil
  local x = n
  while x and x.parent do
    action = x.data.keys and x.data.keys[lhs]
    if action then n = x break end
    x = x.parent
  end
  action = action or self.opts.keys and self.opts.keys[lhs]
  if not action then return api.nvim_feedkeys(vim.keycode(lhs), "n", false) end
  if self.opts.on then self.opts.on({ action = action, node = n and n.id, data = n and n.data, key = lhs }) end
end

function V:map(lhs)
  if self.mapped[lhs] then return end
  self.mapped[lhs] = true
  vim.keymap.set("n", lhs, function() self:press(lhs) end, { buffer = self.buf, nowait = true })
end

return V

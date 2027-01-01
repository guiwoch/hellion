-- Makes nvim match a frame. The only place that writes to a buffer or moves a window.
-- Knows rows, not nodes: what a row looks like it asks as plain data, for the rows nvim draws.
local api = vim.api
local P = {}
P.__index = P
local ns, margins = api.nvim_create_namespace("engine"), api.nvim_create_namespace("engine.margins")
local by_win = {}

-- on_beside (a field): told when what nvim draws beside the rows has another width
-- look(first, last) -> { [row] = { spans, tints, over, guides } }
--   spans, tints: { from, to, highlight, … } in bytes, to = -1: the row's end
--   over, guides: { column, text, highlight, … }, drawn over the row
function P.new(win, look)
  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].undolevels, vim.bo[buf].modifiable, vim.bo[buf].bufhidden = -1, false, "wipe"
  api.nvim_win_set_buf(win, buf)
  local self = setmetatable({ win = win, buf = buf, look = look, rows = 0 }, P)
  by_win[win] = self
  return self
end
function P:close() self:hide(false) if by_win[self.win] == self then by_win[self.win] = nil end end

-- the empty cells before a row's text, made so that they are no part of it
local cells = setmetatable({}, { __index = function(t, n) t[n] = { { (" "):rep(n) } } return t[n] end })

-- frame: { splices = { { first, last, lines, margins } }, recolour = { { first, last } }, top, line, col, jump = taken to another place }
function P:paint(frame)
  local buf, win = self.buf, self.win
  if #frame.splices > 0 then
    vim.bo[buf].modifiable = true
    local ok, err = pcall(function()
      for _, s in ipairs(frame.splices) do
        -- (nvim never has less than one row; an empty window's belongs to nobody)
        local last = self.rows == 0 and 1 or s[2]
        if last > s[1] then api.nvim_buf_clear_namespace(buf, margins, s[1], last) end
        api.nvim_buf_set_lines(buf, s[1], last, false, s[3])
        for i, n in ipairs(s[4]) do
          if n > 0 then api.nvim_buf_set_extmark(buf, margins, s[1] + i - 1, 0, { virt_text = cells[n], virt_text_pos = "inline" }) end
        end
        self.rows = self.rows + #s[3] - (s[2] - s[1])
      end
    end)
    vim.bo[buf].modifiable = false
    if not ok then error(err, 0) end
  end
  local info, cur = vim.fn.getwininfo(win)[1], api.nvim_win_get_cursor(win)
  if info.topline ~= frame.top or cur[1] ~= frame.line or info.leftcol ~= 0 or (frame.jump and cur[2] ~= frame.col) then
    api.nvim_win_call(win, function() vim.fn.winrestview({ topline = frame.top, lnum = frame.line, col = frame.col, leftcol = 0 }) end)
    -- (else j and k still aim for the column of the place it was taken from)
    if frame.jump then api.nvim_win_set_cursor(win, { frame.line, frame.col }) end
  end
  for _, r in ipairs(frame.recolour) do
    local a, b = math.max(r[1], frame.top - 1), math.min(r[2], frame.top - 1 + info.height, math.max(1, self.rows))
    -- (experimental in nvim; used here only)
    if a < b then api.nvim__redraw({ win = win, range = { a, b }, valid = true, flush = false }) end
  end
end

-- all rows on screen, drawn again
function P:again()
  local a = vim.fn.getwininfo(self.win)[1]
  api.nvim__redraw({ win = self.win, range = { a.topline - 1, math.min(a.botline, math.max(1, self.rows)) }, valid = true, flush = false })
end

-- hidden: something drawn stands for the cursor
local cursor, hidden_by = nil, setmetatable({}, { __mode = "k" })
function P:hide(hidden)
  hidden_by[self] = hidden or nil
  if next(hidden_by) then
    api.nvim_set_hl(0, "EngineHidden", { blend = 100, nocombine = true })
    if not cursor then
      cursor = vim.o.guicursor
      vim.o.guicursor = "a:EngineHidden"
    end
  elseif cursor then vim.o.guicursor, cursor = cursor, nil end
end

local ids = {}
local function id(name)
  if not name then return 0 end
  local x = ids[name]
  if not x then x = api.nvim_get_hl_id_by_name(name) ids[name] = x end
  return x
end

local function colour(buf, r, spans, priority)
  local cap = priority < 4000 and 3999 or 60000
  for k = 1, #spans, 3 do
    local to = spans[k + 1]
    api.nvim_buf_set_extmark(buf, ns, r, spans[k], { end_row = to < 0 and r + 1 or r, end_col = math.max(0, to), hl_group = id(spans[k + 2]),
      ephemeral = true, strict = false, priority = math.min(cap, priority + k) })
  end
end

local function above(buf, r, list)
  for k = 1, #list, 3 do
    local col = list[k]
    local o = { virt_text = { { list[k + 1], list[k + 2] } }, ephemeral = true }
    if col < 0 then o.virt_text_pos, o.hl_mode = "eol", "combine"
    else o.virt_text_win_col, o.virt_text_pos = col, "overlay" end
    api.nvim_buf_set_extmark(buf, ns, r, 0, o)
  end
end

-- (nvim knows how wide the numbers and signs beside the rows are only once it has drawn them)
local seen = {}
api.nvim_set_decoration_provider(ns, {
  on_end = function()
    for i, p in ipairs(seen) do
      seen[i] = nil
      local x = vim.fn.getwininfo(p.win)[1]
      if x and p.beside ~= x.textoff then p.beside = x.textoff if p.on_beside then vim.schedule(p.on_beside) end end
    end
  end,
  on_win = function(_, win, buf, top, bot)
    local p = by_win[win]
    if not p or p.buf ~= buf then return false end
    p.drawn, p.painted = p.look(top, bot + 1), {}
    seen[#seen + 1] = p
  end,
  on_range = function(_, win, buf, first, _, last)
    local p = by_win[win]
    local drawn, painted = p and p.drawn, p and p.painted
    if not drawn then return end
    local filled = false
    for r = first, last do
      if not painted[r] then
        local x = drawn[r]
        if x == nil and not filled and p.rows > 0 then
          filled = true
          for k, v in pairs(p.look(first, last + 1)) do drawn[k] = v end
          x = drawn[r]
        end
        if x then
          painted[r] = true
          if x.spans then colour(buf, r, x.spans, 100) end
          if x.tints then colour(buf, r, x.tints, 4000) end
          if x.over then above(buf, r, x.over) end
          if x.guides then above(buf, r, x.guides) end
        end
      end
    end
  end,
})
return P

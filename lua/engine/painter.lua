-- Makes nvim match a frame. The only place that writes to a buffer or moves a window.
-- Knows rows, not nodes: what a row looks like it asks as plain data, for the rows nvim draws.
local api = vim.api
local P = {}
P.__index = P
local ns = api.nvim_create_namespace("engine")
local by_win = {}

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
function P:close() if by_win[self.win] == self then by_win[self.win] = nil end end

-- frame: { splices = { { first, last, lines } }, recolour = { { first, last } }, top, line, col }
function P:paint(frame)
  local buf, win = self.buf, self.win
  if #frame.splices > 0 then
    vim.bo[buf].modifiable = true
    for _, s in ipairs(frame.splices) do
      -- (nvim never has less than one row; an empty window's belongs to nobody)
      api.nvim_buf_set_lines(buf, s[1], self.rows == 0 and 1 or s[2], false, s[3])
      self.rows = self.rows + #s[3] - (s[2] - s[1])
    end
    vim.bo[buf].modifiable = false
  end
  local info = vim.fn.getwininfo(win)[1]
  if info.topline ~= frame.top or api.nvim_win_get_cursor(win)[1] ~= frame.line then
    api.nvim_win_call(win, function() vim.fn.winrestview({ topline = frame.top, lnum = frame.line, col = frame.col, leftcol = info.leftcol }) end)
  end
  for _, r in ipairs(frame.recolour) do
    local a, b = math.max(r[1], frame.top - 1), math.min(r[2], frame.top - 1 + info.height, math.max(1, self.rows))
    -- (experimental in nvim; used here only)
    if a < b then api.nvim__redraw({ win = win, range = { a, b }, valid = true, flush = false }) end
  end
end

local ids = {}
local function id(name)
  local x = ids[name]
  if not x then x = api.nvim_get_hl_id_by_name(name) ids[name] = x end
  return x
end

local function colour(buf, r, spans, priority)
  for k = 1, #spans, 3 do
    local to = spans[k + 1]
    api.nvim_buf_set_extmark(buf, ns, r, spans[k], { end_row = to < 0 and r + 1 or r, end_col = math.max(0, to), hl_group = id(spans[k + 2]),
      ephemeral = true, strict = false, priority = priority + k })
  end
end

local function above(buf, r, list)
  for k = 1, #list, 3 do
    api.nvim_buf_set_extmark(buf, ns, r, 0, { virt_text = { { list[k + 1], list[k + 2] } }, virt_text_win_col = list[k],
      virt_text_pos = "overlay", ephemeral = true })
  end
end

api.nvim_set_decoration_provider(ns, {
  on_win = function(_, win, buf, top, bot)
    local p = by_win[win]
    if not p or p.buf ~= buf then return false end
    p.drawn = p.look(top, bot + 1)
  end,
  on_range = function(_, win, buf, first, _, last)
    local drawn = by_win[win].drawn
    for r = first, last do
      local x = drawn[r]
      if x then
        if x.spans then colour(buf, r, x.spans, 100) end
        if x.tints then colour(buf, r, x.tints, 4000) end
        if x.over then above(buf, r, x.over) end
        if x.guides then above(buf, r, x.guides) end
      end
    end
  end,
})
return P

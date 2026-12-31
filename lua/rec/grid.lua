-- The screen, rebuilt from the updates nvim sends a UI.
local M = {}

-- the updates that say what is on screen; the rest is not recorded
M.KEPT = {
  grid_resize = true, grid_clear = true, grid_line = true, grid_scroll = true, grid_cursor_goto = true,
  hl_attr_define = true, default_colors_set = true, mode_change = true, flush = true,
}

function M.new()
  local g = { w = 0, h = 0, cur = { 0, 0 }, mode = "normal", hl = {}, colors = {} }
  local text, attr, rows = {}, {}, {} -- cells, their highlight ids, and each row as a string once asked for

  local function blank(y)
    local t, a = {}, {}
    for x = 1, g.w do t[x], a[x] = " ", 0 end
    text[y], attr[y], rows[y] = t, a, nil
  end

  local apply = {
    grid_resize = function(a)
      local ot, oa, ow, oh = text, attr, g.w, g.h
      g.w, g.h, text, attr, rows = a[2], a[3], {}, {}, {}
      for y = 0, g.h - 1 do
        blank(y)
        if y < oh then for x = 1, math.min(ow, g.w) do text[y][x], attr[y][x] = ot[y][x], oa[y][x] end end
      end
    end,
    grid_clear = function() for y = 0, g.h - 1 do blank(y) end end,
    grid_line = function(a)
      local y, x, id = a[2], a[3] + 1, 0
      local t, h = text[y], attr[y]
      if not t then return end
      for _, cell in ipairs(a[4]) do
        id = cell[2] or id
        for _ = 1, cell[3] or 1 do t[x], h[x] = cell[1], id x = x + 1 end
      end
      rows[y] = nil
    end,
    grid_scroll = function(a)
      local top, bot, left, right, n = a[2], a[3], a[4] + 1, a[5], a[6]
      local from, to, step = top, bot - n - 1, 1
      if n < 0 then from, to, step = bot - 1, top - n, -1 end
      for y = from, to, step do
        for x = left, right do text[y][x], attr[y][x] = text[y + n][x], attr[y + n][x] end
        rows[y] = nil
      end
    end,
    grid_cursor_goto = function(a) g.cur = { a[2], a[3] } end,
    hl_attr_define = function(a) g.hl[a[1]] = a[2] end,
    default_colors_set = function(a) g.colors = { fg = a[1], bg = a[2] } end,
    mode_change = function(a) g.mode = a[1] end,
  }

  -- One update: { name, args, args, … }. True when a screen is complete.
  function g.apply(ev)
    local fn = apply[ev[1]]
    if fn then for i = 2, #ev do fn(ev[i]) end end
    return ev[1] == "flush"
  end

  function g.row(y)
    if not rows[y] then rows[y] = (table.concat(text[y]):gsub("%s+$", "")) end
    return rows[y]
  end

  -- every row as text, 0 to h - 1
  function g.lines()
    local out = {}
    for y = 0, g.h - 1 do out[y] = g.row(y) end
    return out
  end

  function g.cells(y) return text[y], attr[y] end
  return g
end

return M

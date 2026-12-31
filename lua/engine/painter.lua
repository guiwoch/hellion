-- Makes nvim match a frame. The only place that writes to a buffer.
local api = vim.api
local P = {}
local ns = api.nvim_create_namespace("engine")
local by_win = {} -- window -> view

function P.watch(view) by_win[view.win] = view end
function P.forget(view) if by_win[view.win] == view then by_win[view.win] = nil end end

-- frame: { splices, recolour = { { first, last } }, top, line, col }
function P.paint(view, frame)
  local buf, win = view.buf, view.win
  if #frame.splices > 0 then
    vim.bo[buf].modifiable = true
    for _, s in ipairs(frame.splices) do
      -- (nvim never has less than one row; an empty view's belongs to nobody)
      local a, b = s[1], s[2]
      if view.empty then b = 1 end
      view.rows = view.rows + #s[3] - (s[2] - a)
      api.nvim_buf_set_lines(buf, a, b, false, s[3])
      view.empty = view.rows == 0
    end
    vim.bo[buf].modifiable = false
  end
  local info = vim.fn.getwininfo(win)[1]
  if frame.top and (info.topline ~= frame.top or api.nvim_win_get_cursor(win)[1] ~= frame.line) then
    api.nvim_win_call(win, function() vim.fn.winrestview({ topline = frame.top, lnum = frame.line, col = frame.col, leftcol = info.leftcol }) end)
  end
  local top = (frame.top or info.topline) - 1
  for _, r in ipairs(frame.recolour) do
    local a, b = math.max(r[1], top), math.min(r[2], top + info.height, math.max(1, view.rows))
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

-- colours are given for the rows nvim draws, while it draws them
api.nvim_set_decoration_provider(ns, {
  on_win = function(_, win, buf, top, bot)
    local v = by_win[win]
    if not v or v.buf ~= buf then return false end
    v.drawn = {}
    v.flow:each(top, bot + 1, function(n, i, r) v.drawn[r] = { n, i } end)
  end,
  on_range = function(_, win, buf, first, _, last)
    local v = by_win[win]
    local mark = api.nvim_buf_set_extmark
    for r = first, last do
      local x = v.drawn[r]
      if x then
        local n, i = x[1], x[2]
        local s = v.flow:laid(n).spans[i]
        if s then
          for k = 1, #s, 3 do
            mark(buf, ns, r, s[k], { end_col = s[k + 1], hl_group = id(s[k + 2]), ephemeral = true, strict = false, priority = 100 + k })
          end
        end
        for d = 1, n.depth do
          mark(buf, ns, r, 0, { virt_text = { { "│", "EngineGuide" } }, virt_text_win_col = (d - 1) * 2, virt_text_pos = "overlay", ephemeral = true })
        end
        local t = v.tints[n]
        if t then
          -- newest last; each colours from its start to where the next begins
          local to_row, to_col = math.huge, 0
          for k = #t, 1, -1 do
            local f = t[k]
            if i < to_row or (i == to_row and to_col > 0) then
              if i >= f.row then
                local from = i == f.row and f.col or 0
                local to = i == to_row and to_col or nil
                mark(buf, ns, r, from, { end_row = not to and r + 1 or r, end_col = to or 0, hl_group = id(f.tint.at(f.p or 0)), ephemeral = true, strict = false, priority = 4000 })
              end
            end
            to_row, to_col = f.row, f.col
          end
        end
      end
    end
  end,
})

return P

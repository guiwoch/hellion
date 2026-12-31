-- Trees in the transcript: the building block for anything drawn nested
-- under a header row (a turn's tool call group, a call's details).
--
-- A node is the rows emitted under one key. Its first row (off 0) is its
-- head; the rest are its body. Every row's mark carries `levels`: the nodes
-- it sits in, innermost first, each `{ key, char }` with the guide character
-- that node draws down its rows. Nesting under a parent is drawn with
-- `nest`, which hangs the dotted guide from the parent's arrow.
--
-- Moving in the tree: `up` (h) selects the next level out and lights its
-- guide; the cursor moves onto that guide (drawn there, the real one is
-- hidden: it cannot sit on virtual text), and j/k move it along. `down` (l)
-- goes back in, and from the last level puts the cursor back where it was,
-- opening what was folded on the way. While a level is selected, folding
-- acts on it. On the level's own head row (no guide) the real cursor shows.
local M = {}

M.DOTTED = "┊" -- a node nested in a group
M.SOLID = "│" -- a node's own body (a call's details)
M.FOCUS = "HellionTreeFocus"
M.CURSOR = "HellionTreeCursor"

-- The guide for one level, 2 columns wide, in the column of the parent's
-- arrow (the parent's rows start after a 2-column indent).
function M.guide(char, hl)
  return { { "  ", "Normal" }, { (char or M.DOTTED) .. " ", hl or "HellionDim" } }
end

-- Rows for a child node, drawn 2 columns narrower than the parent and moved
-- right by 2, with the guide in place of the row's own leading indent.
-- Copies: the rows may be cached for the node drawn on its own too.
function M.nest(rows, guide)
  guide = guide or M.guide()
  local out = {}
  for i, r in ipairs(rows) do
    local c = {}
    for k, v in pairs(r) do c[k] = v end
    local pre = r.pre or {}
    local first = pre[1] and pre[1][1] or ""
    c.pre = { guide[1], guide[2] }
    if first:sub(1, 2) == "  " then
      -- the row's own 2-column indent becomes the guide's second column pair
      if #first > 2 then c.pre[3] = { first:sub(3), pre[1][2] } end
      for k = 2, #pre do c.pre[#c.pre + 1] = pre[k] end
    else
      -- no indent to take over (a bar or a band): the guide goes before it
      for _, chunk in ipairs(pre) do c.pre[#c.pre + 1] = chunk end
    end
    c.sig = nil
    out[i] = c
  end
  return out
end

-- The pre for a blank row between children, so the guide stays unbroken.
function M.gap_pre(guide)
  return guide or M.guide()
end

-- The levels of a row: its own node if the row is in its body and the node
-- draws one (`body`, a guide char), then the node it nests under.
function M.levels(key, off, body, parent)
  local out = {}
  if body and off > 0 then out[#out + 1] = { key = key, char = body } end
  if parent then out[#out + 1] = { key = parent, char = M.DOTTED } end
  return out
end

-- The selected level, or nil.
function M.focus(S)
  local t = S.tree
  return t and t.levels[t.depth]
end

local function within(m, key)
  if not m then return false end
  if m.key == key then return true end
  for _, lv in ipairs(m.levels or {}) do
    if lv.key == key then return true end
  end
  return false
end

-- Does the row draw the selected level's guide?
local function on_spine(f, m)
  for _, lv in ipairs(m and m.levels or {}) do
    if lv.key == f.key then return true end
  end
  return false
end

-- A row as the tree draws it: an empty row with an indent gets a space, so
-- the cursor lands after the indent (or your messages' bar) and not at the
-- margin (blank_rows.lua keeps that space out of yanks and out of { and });
-- in the selected level, the guide is lit, and on the cursor's row it is the
-- cursor.
function M.decorate(S, m, r)
  local blank = r.text == "" and r.pre
  local f = M.focus(S)
  local lit = f and on_spine(f, m)
  if not blank and not lit then return r end
  local c = {}
  for k, v in pairs(r) do c[k] = v end
  c.sig = nil
  if blank then c.text = " " end
  if not lit then return c end
  local here = S.tree.at and S.tree.at.key == m.key and S.tree.at.off == m.off
  c.pre = {}
  for _, chunk in ipairs(r.pre or {}) do
    local i = chunk[1]:find(f.char, 1, true)
    if not i then
      c.pre[#c.pre + 1] = chunk
    elseif not here then
      c.pre[#c.pre + 1] = { chunk[1], M.FOCUS }
    else
      local j = i + #f.char
      if i > 1 then c.pre[#c.pre + 1] = { chunk[1]:sub(1, i - 1), chunk[2] } end
      c.pre[#c.pre + 1] = { f.char, M.CURSOR }
      if j <= #chunk[1] then c.pre[#c.pre + 1] = { chunk[1]:sub(j), M.FOCUS } end
    end
  end
  return c
end

-- h: select the next level out. Returns false when there is none to take
-- (h then moves left as usual): only from the start of a row, unless a
-- level is already selected.
function M.up(S, line, col)
  local t = S.tree
  if t then
    if t.depth < #t.levels then t.depth = t.depth + 1 end
    return true
  end
  local m = S.marks[line]
  if col > 0 or not m or not m.levels or #m.levels == 0 then return false end
  S.tree = { depth = 1, levels = m.levels, from = { key = m.key, off = m.off, col = col },
    at = { key = m.key, off = m.off } }
  return true
end

-- l: go back in one level. `open(key)` unfolds a node. Returns false when no
-- level is selected (l then moves right as usual), or the line to put the
-- cursor back on once the last level is left.
function M.down(S, open)
  local t = S.tree
  if not t then return false end
  t.depth = t.depth - 1
  -- whatever holds the new selection (or the row we came from) is opened
  for i = t.depth + 1, #t.levels do open(t.levels[i].key) end
  if t.depth > 0 then return true end
  S.tree = nil
  return t.from
end

-- The line a remembered row is on now, or nil if it is not drawn.
function M.find(S, from)
  for l, m in pairs(S.marks) do
    if m.key == from.key and m.off == from.off then return l end
  end
  local first = S.key_first[from.key]
  return first
end

-- On a cursor move: a move out of the selected level drops the selection;
-- inside it, the drawn cursor follows. Returns true when the rows need
-- drawing again.
function M.moved(S, line)
  local f = M.focus(S)
  if not f then return false end
  local m = S.marks[line]
  if not (m and (m.key == f.key or on_spine(f, m))) then
    S.tree = nil
    return true
  end
  local at = S.tree.at
  if at and at.key == m.key and at.off == m.off then return false end
  S.tree.at = { key = m.key, off = m.off }
  return true
end

-- The real cursor: hidden while the drawn one stands in for it (the cursor
-- is on the selected level's guide, in this window). Call after drawing.
local saved
function M.sync_cursor(S, win)
  local f = M.focus(S)
  local hide = false
  if f and vim.api.nvim_get_current_win() == win then
    hide = on_spine(f, S.marks[vim.api.nvim_win_get_cursor(win)[1]])
  end
  if hide and not saved then
    saved = vim.o.guicursor
    vim.api.nvim_set_hl(0, "HellionHiddenCursor", { blend = 100, fg = "#1f1f1f", bg = "#1f1f1f" })
    vim.o.guicursor = "a:HellionHiddenCursor"
  elseif not hide and saved then
    vim.o.guicursor = saved
    saved = nil
  end
end

return M

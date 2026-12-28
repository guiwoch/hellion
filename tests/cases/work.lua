-- A turn's tool calls: the folded row on a grey band; opened, its calls and
-- notes set in a little from the answer.
local root = vim.env.HELLION_ROOT
local T = dofile(root .. "/tests/lib.lua")
local S = T.start_hellion(root)

local tw, tb = T.win("Hellion transcript")
local cw, cb = T.win("Hellion compose")
T.assert(tw and tb and cw and cb, "windows not ready")
T.wait(5000, function() return S.acp and S.acp.session_id ~= nil end, "acp session_id")

-- the fake's first turn edits two files: a group of two tool calls
vim.api.nvim_buf_set_lines(cb, 0, -1, false, { "go" })
S.send()
T.wait(5000, function() return S.effective() == "idle" and T.find_line(tb, "Edited a.txt") ~= nil end, "turn")

local function rows(kind)
  local out = {}
  for l = 1, vim.api.nvim_buf_line_count(tb) do
    local m = S.marks[l]
    if m and m.kind == kind and m.row then out[#out + 1] = vim.tbl_extend("force", m, { line = l }) end
  end
  return out
end
local work = rows("work")[1]
T.assert(work, "no tool calls row")
T.assert(work.row.band == "HellionWorkBand", "the tool calls row should be on a band: " .. tostring(work.row.band))
T.assert(work.row.band_from == #"▸ ", "the band should start after the arrow: " .. tostring(work.row.band_from))
T.pass("the tool calls row has a grey band, after its arrow")

S.work_open[work.key] = true
S.redraw()
local tools = rows("tool")
T.assert(#tools == 2, "two tool rows expected, got " .. #tools)
for _, m in ipairs(tools) do
  local pre = m.row.pre or {}
  T.assert(pre[1] and pre[1][1] == "  " and pre[2] and pre[2][1] == "┊ ",
    "a tool in an open group should hang from the guide: " .. vim.inspect(pre))
  T.assert(m.parent == work.key, "a tool in a group should know its parent: " .. tostring(m.parent))
end
local text = rows("text")[1]
T.assert(text and #(text.row.pre or {}) == 1, "the answer keeps its indent: " .. vim.inspect(text and text.row.pre))
T.assert(not text.parent, "the answer sits in no group")
T.pass("an open group's calls are set in from the answer, on a dotted guide")

-- the guide runs down an open call's details too, and h climbs the tree:
-- detail -> its call -> the group's row; za there folds the whole group
local first = rows("tool")[1]
S.open_tools[first.item.id] = true
S.redraw()
local detail
for l = 1, vim.api.nvim_buf_line_count(tb) do
  local m = S.marks[l]
  if m and m.key == first.item.id and m.off > 0 then detail = l; break end
end
T.assert(detail, "the open call should have detail rows")
local dpre = S.marks[detail].row.pre
T.assert(dpre[2] and dpre[2][1] == "┊ ", "the guide runs down the details: " .. vim.inspect(dpre))
vim.api.nvim_set_current_win(tw)
local function cur() return vim.api.nvim_win_get_cursor(tw) end
local function lit(l)
  local out = ""
  for _, c in ipairs(S.marks[l].row.pre or {}) do
    if c[2] == "HellionTreeFocus" or c[2] == "HellionTreeCursor" then out = out .. c[1] end
  end
  return out ~= "" and out or nil
end
local function drawn_cursor(l)
  for _, c in ipairs(S.marks[l].row.pre or {}) do
    if c[2] == "HellionTreeCursor" then return c[1] end
  end
end
vim.api.nvim_win_set_cursor(tw, { detail, 2 })
T.keys("h")
T.assert(cur()[1] == detail and cur()[2] < 2 and not S.tree, "h inside a row moves left: " .. vim.inspect(cur()))
vim.api.nvim_win_set_cursor(tw, { detail, 0 })
T.keys("h")
T.assert(cur()[1] == detail, "h selects, the cursor stays: " .. vim.inspect(cur()))
T.assert(lit(detail) and lit(detail):find("│"), "h lights the call's guide: " .. tostring(lit(detail)))
T.assert(drawn_cursor(detail) == "│", "the cursor is drawn on the guide: " .. tostring(drawn_cursor(detail)))
T.assert(vim.o.guicursor == "a:HellionHiddenCursor", "the real cursor is hidden: " .. vim.o.guicursor)
T.keys("h")
T.assert(cur()[1] == detail, "h again: the cursor still stays")
T.assert(lit(detail) and lit(detail):find("┊"), "h again lights the group's guide: " .. tostring(lit(detail)))
T.assert(drawn_cursor(detail) == "┊", "the cursor moves out to the group's guide: " .. tostring(drawn_cursor(detail)))
local second = S.key_first[rows("tool")[#rows("tool")].key]
T.assert(lit(second) and lit(second):find("┊"), "the whole group's guide is lit")
T.assert(not drawn_cursor(second), "only the cursor's row draws the cursor")
vim.api.nvim_win_set_cursor(tw, { second, 0 })
vim.api.nvim_exec_autocmds("CursorMoved", { buffer = tb })
T.assert(S.tree and drawn_cursor(second) == "┊" and not drawn_cursor(detail), "j/k move the drawn cursor along the guide")
vim.api.nvim_win_set_cursor(tw, { detail, 0 })
vim.api.nvim_exec_autocmds("CursorMoved", { buffer = tb })
T.pass("h selects the call, then the group; the cursor moves onto the lit guide")

T.keys("za")
T.wait(1000, function() return #rows("tool") == 0 end, "za with the group selected folds the group")
T.assert(S.marks[cur()[1]].kind == "work", "the cursor waits on the group's row")
T.assert(vim.o.guicursor ~= "a:HellionHiddenCursor", "on the group's row the real cursor shows")
T.assert(T.find_line(tb, "Edited a.txt"), "the answer stays")
T.keys("l")
T.assert(#rows("tool") > 0 and lit(S.key_first[first.item.id] + 1), "l opens the group, the call selected")
T.keys("l")
T.assert(not S.tree, "l from the last level drops the selection")
local back = S.marks[cur()[1]]
T.assert(back.key == first.item.id and back.off == S.marks[detail].off and cur()[2] == 0,
  "l puts the cursor back where h was pressed: " .. vim.inspect(cur()))
T.pass("za folds the selected group; l goes back in, to where h was pressed")

vim.api.nvim_win_set_cursor(tw, { detail, 0 })
T.keys("h")
vim.api.nvim_win_set_cursor(tw, { T.find_line(tb, "Edited a.txt"), 0 })
vim.api.nvim_exec_autocmds("CursorMoved", { buffer = tb })
T.assert(not S.tree, "moving out of the selected level drops it")
T.assert(vim.o.guicursor ~= "a:HellionHiddenCursor", "and the real cursor is back")
T.pass("moving out of the selection drops it")

-- a blank row with an indent holds a space, so the cursor lands after the indent
S.open_tools[first.item.id] = true
S.work_open[work.key] = true
S.redraw()
for l = 1, vim.api.nvim_buf_line_count(tb) do
  local m = S.marks[l]
  if m and m.row and m.row.pre and not m.row.band then
    T.assert(vim.api.nvim_buf_get_lines(tb, l - 1, l, false)[1] ~= "", "an indented row is empty at line " .. l)
  end
end
T.pass("blank indented rows keep the cursor after the indent")
S.work_open[work.key] = false
S.open_tools = {}
S.redraw()

-- a second turn, then zr opens every section and zm folds them all, answers kept
vim.api.nvim_set_current_win(cw)
vim.api.nvim_buf_set_lines(cb, 0, -1, false, { "again" })
S.send()
T.wait(5000, function() return S.effective() == "idle" and T.find_line(tb, "Edited a.txt (turn 2)") ~= nil end, "turn 2")
vim.api.nvim_set_current_win(tw)
T.keys("zr")
T.assert(#rows("tool") >= 4, "zr should open both sections: " .. #rows("tool"))
T.keys("zm")
T.assert(#rows("tool") == 0, "zm should fold every section: " .. #rows("tool"))
T.assert(T.find_line(tb, "Edited a.txt (turn 1)") and T.find_line(tb, "Edited a.txt (turn 2)"), "answers stay open")
T.pass("zr / zm open and fold every tool call section, answers left open")

-- a turn with tools -> assistant text -> Approve -> tools -> answer splits into
-- two separate work groups, keeping assistant text and the Approve card at top
-- level and usable even when tool usage is collapsed
vim.api.nvim_set_current_win(cw)
vim.api.nvim_buf_set_lines(cb, 0, -1, false, { "splitwork" })
S.send()
T.wait(5000, function()
  return T.find_line(tb, "Proposal before approval.") ~= nil
    and T.find_line(tb, "Approve") ~= nil
    and T.find_line(tb, "Allow") ~= nil
end, "approve card")
vim.api.nvim_set_current_win(tw)
T.keys("zm")
T.assert(T.find_line(tb, "Proposal before approval.") ~= nil, "mid-turn text stays visible when work is folded")
local prop_l = T.find_line(tb, "Proposal before approval.")
T.assert(S.marks[prop_l].kind == "text" and not S.marks[prop_l].parent,
  "mid-turn text should be top-level text, not a work note: " .. vim.inspect(S.marks[prop_l]))
local app_l = T.find_line(tb, "Approve")
T.assert(app_l ~= nil and not S.marks[app_l].parent, "Approve card must sit outside tool groups")
T.assert(T.find_line(tb, "Allow") ~= nil, "Approve options stay visible when tool usage is collapsed")
T.goto_pat(tw, "Allow")
T.keys("<CR>")
T.wait(5000, function() return S.effective() == "idle" and T.find_line(tb, "Done after approval.") ~= nil end, "post-approval turn")
local split_turn = S.turns[#S.turns]
local split_works = {}
for _, m in ipairs(rows("work")) do
  if m.turn == split_turn then split_works[#split_works + 1] = m end
end
T.assert(#split_works == 2, "turn should split into 2 work groups, got " .. #split_works)
T.assert(split_works[1].key ~= split_works[2].key, "work groups should have distinct keys")
-- toggle only the second work group; the first stays folded
vim.api.nvim_win_set_cursor(tw, { split_works[2].line, 0 })
T.keys("<CR>")
T.wait(1000, function() return T.find_line(tb, "c.txt") ~= nil end, "second work group opened")
T.assert(T.find_line(tb, "b.txt") == nil, "first work group should remain folded")
T.pass("assistant text and Approve cards sit outside split work groups and work when collapsed")

T.done()

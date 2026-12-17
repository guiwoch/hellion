-- A redraw that comes in between your k and the screen's scroll (a timer, or
-- text streaming in) must not undo the scroll: k on the top screen line
-- scrolls up, every time.
vim.env.FAKE_PROFILE = "agy"
local root = vim.env.HELLION_ROOT
local T = dofile(root .. "/tests/lib.lua")
local S = T.start_hellion(root)
local api = vim.api

local tw, tb = T.win("Hellion transcript")
local cw, cb = T.win("Hellion compose")
T.assert(tw and tb and cw and cb, "windows not ready")
T.wait(5000, function() return S.acp and S.acp.session_id ~= nil end, "acp session_id")

for i = 1, 3 do
  api.nvim_buf_set_lines(cb, 0, -1, false, { "stream " .. i })
  S.send()
  T.wait(5000, function() return S.effective() == "idle" and T.find_line(tb, "Got: stream " .. i) ~= nil end, "turn " .. i)
end
local total = api.nvim_buf_line_count(tb)
T.assert(total > api.nvim_win_get_height(tw) * 2, "not enough history to scroll: " .. total)

api.nvim_set_current_win(tw)
api.nvim_win_set_cursor(tw, { total, 0 })
vim.cmd("redraw")
local top = vim.fn.line("w0", tw)
api.nvim_win_set_cursor(tw, { top, 0 })
api.nvim_exec_autocmds("CursorMoved", { buffer = tb }) -- (keys from a script fire none)
vim.cmd("redraw")
for step = 1, 5 do
  local before = api.nvim_win_get_cursor(tw)[1]
  vim.cmd("normal! k")
  api.nvim_exec_autocmds("CursorMoved", { buffer = tb })
  S.redraw() -- (before the screen catches up, as a timer's redraw would)
  vim.cmd("redraw")
  local now = api.nvim_win_get_cursor(tw)[1]
  T.assert(now == before - 1, ("k %d: the cursor went %d -> %d"):format(step, before, now))
  T.assert(vim.fn.line("w0", tw) == now, ("k %d: the view should start at the cursor %d, starts at %d"):format(step, now, vim.fn.line("w0", tw)))
end
T.pass("k on the top line scrolls up, even with a redraw in between")

-- the same with a redraw that repaints everything (text streaming in)
for step = 1, 5 do
  local before = api.nvim_win_get_cursor(tw)[1]
  vim.cmd("normal! k")
  api.nvim_exec_autocmds("CursorMoved", { buffer = tb })
  S.invalidate(true)
  S.redraw()
  vim.cmd("redraw")
  local now = api.nvim_win_get_cursor(tw)[1]
  T.assert(now == before - 1, ("repaint, k %d: the cursor went %d -> %d"):format(step, before, now))
  T.assert(vim.fn.line("w0", tw) == now, ("repaint, k %d: the view should start at %d, starts at %d"):format(step, now, vim.fn.line("w0", tw)))
end
T.pass("k on the top line scrolls up, even with a repaint in between")

-- on a blank row between two items, a repaint leaves the cursor there
local gap
for l = api.nvim_buf_line_count(tb), 1, -1 do
  if S.marks[l] and S.marks[l].kind == "gap" then gap = l; break end
end
T.assert(gap, "no blank row between items")
api.nvim_win_set_cursor(tw, { gap, 0 })
api.nvim_exec_autocmds("CursorMoved", { buffer = tb })
for _ = 1, 3 do
  S.invalidate(true)
  S.redraw()
end
T.assert(api.nvim_win_get_cursor(tw)[1] == gap, ("the cursor left the blank row %d for %d"):format(gap, api.nvim_win_get_cursor(tw)[1]))
T.pass("a repaint leaves the cursor on a blank row between items")

-- while the agent works: k from the working row (the last line) leaves it,
-- and the text streaming in does not pull the cursor back
api.nvim_set_current_win(cw)
api.nvim_buf_set_lines(cb, 0, -1, false, { "stream once more" })
S.send()
T.wait(2000, function() return T.find_line(tb, "chunk 1") ~= nil end, "streaming")
api.nvim_set_current_win(tw)
local last = api.nvim_buf_line_count(tb)
T.assert(S.marks[last] and S.marks[last].kind == "working", "the last row should be the working row")
api.nvim_win_set_cursor(tw, { last, 0 })
api.nvim_exec_autocmds("CursorMoved", { buffer = tb })
vim.cmd("normal! k")
api.nvim_exec_autocmds("CursorMoved", { buffer = tb })
local left = api.nvim_win_get_cursor(tw)[1]
T.wait(1500, function() return T.find_line(tb, "chunk 15") ~= nil end, "more text")
local now = api.nvim_win_get_cursor(tw)[1]
T.assert(now == left and not S.following,
  ("k from the working row: on %d, then taken to %d of %d (following %s)"):format(left, now, api.nvim_buf_line_count(tb), tostring(S.following)))
T.pass("k leaves the working row while text streams in")
T.wait(5000, function() return S.effective() == "idle" end, "turn end")

T.done()

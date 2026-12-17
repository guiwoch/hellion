-- While the agent works: a row at the end of the history says so (not the
-- status rule), and text streaming in never takes the cursor once you have
-- left the last line; on it, you follow the text.
vim.env.FAKE_PROFILE = "agy"
local root = vim.env.HELLION_ROOT
local T = dofile(root .. "/tests/lib.lua")
local S = T.start_hellion(root)
local api = vim.api

local tw, tb = T.win("Hellion transcript")
local cw, cb = T.win("Hellion compose")
T.assert(tw and tb and cw and cb, "windows not ready")
T.wait(5000, function() return S.acp and S.acp.session_id ~= nil end, "acp session_id")

local function cursor() return api.nvim_win_get_cursor(tw)[1] end
local function last() return api.nvim_buf_line_count(tb) end
local function moved() api.nvim_exec_autocmds("CursorMoved", { buffer = tb }) end

-- some history to move around in
for i = 1, 3 do
  vim.api.nvim_buf_set_lines(cb, 0, -1, false, { "message " .. i })
  S.send()
  T.wait(3000, function() return S.effective() == "idle" and T.find_line(tb, "Got: message " .. i) ~= nil end, "turn " .. i)
end

-- 1. Working: a row at the end of the history, nothing on the rule
vim.api.nvim_buf_set_lines(cb, 0, -1, false, { "stream please" })
S.send()
T.wait(2000, function() return T.find_line(tb, "chunk 1") ~= nil end, "streaming")
local m = S.marks[last()]
T.assert(m and m.kind == "working", "the last row should say the agent works: " .. vim.inspect(m and m.kind))
T.assert(not vim.o.statusline:find("working", 1, true) and not (vim.wo[tw].statusline or ""):find("working", 1, true),
  "the rule should not say working")
T.pass("working: shown at the end of the history, not on the rule")

-- 2. Leave the last line while text streams in: the cursor stays where you put it
api.nvim_set_current_win(tw)
api.nvim_win_set_cursor(tw, { 3, 0 })
moved()
T.wait(3000, function() return S.effective() == "idle" and T.find_line(tb, "chunk 19") ~= nil end, "stream done")
T.assert(cursor() == 3, "the cursor was taken to " .. cursor() .. " of " .. last())
T.assert(not S.following, "should not be following after leaving the last line")
T.pass("streaming text leaves the cursor where you put it")

-- 3. On the last line, you follow
api.nvim_win_set_cursor(tw, { last(), 0 })
moved()
T.assert(S.following, "on the last line you follow")
api.nvim_set_current_win(cw)
vim.api.nvim_buf_set_lines(cb, 0, -1, false, { "stream again" })
S.send()
T.wait(3000, function() return S.effective() == "idle" and T.find_line(tb, "Got: stream again") ~= nil end, "second stream")
T.assert(cursor() == last(), ("following: cursor %d of %d"):format(cursor(), last()))
local h = vim.api.nvim_win_get_height(tw)
local top = vim.fn.line("w0", tw)
T.assert(last() - top + 1 <= h - math.floor(h / 4),
  ("following: the end should sit a quarter above the bottom (top %d, last %d, height %d)"):format(top, last(), h))
T.pass("on the last line the cursor follows the text, with room below it")

T.done()

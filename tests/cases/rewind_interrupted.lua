-- Rewind on an interrupted message with no agent cursor (e.g. agy or a
-- turn cancelled before cursor_update): offers "Edit message", drops the
-- interrupted turn from the transcript, clears the interrupted state, and
-- puts the message back in the compose box.
local root = vim.env.HELLION_ROOT
vim.env.FAKE_PROFILE = "agy"

local T = dofile(root .. "/tests/lib.lua")
local S = T.start_hellion(root)

local tw, tb = T.win("Hellion transcript")
local cw, cb = T.win("Hellion compose")
T.assert(tw and tb and cw and cb, "windows not ready")
T.wait(5000, function() return S.acp and S.acp.session_id ~= nil end, "agy session_id")

-- Turn 1 completes normally
vim.api.nvim_buf_set_lines(cb, 0, -1, false, { "first message" })
S.send()
T.wait(4000, function() return S.effective() == "idle" and T.find_line(tb, "Got: first message") ~= nil end, "turn 1")

-- Turn 2 is interrupted (stopReason = cancelled, no cursor)
vim.api.nvim_buf_set_lines(cb, 0, -1, false, { "cancel this typo" })
S.send()
T.wait(4000, function() return S.effective() == "idle" and S.interrupted ~= nil end, "turn 2 interrupted")

-- Press x on the interrupted second message
local notes = T.capture_notify()
T.goto_pat(tw, "cancel this typo")
T.keys("x")
T.wait(3000, function() return T.text(tb):find("Edit message", 1, true) ~= nil end, "Edit message choice shown")
for _, n in ipairs(notes) do
  T.assert(not n.msg:find("Nothing to rewind", 1, true), "should not say Nothing to rewind: " .. n.msg)
end
T.pass("interrupted cursorless message shows Edit message rewind choice")

-- Pick 1 (Edit message)
T.keys("1")
T.wait(3000, function() return T.text(cb):find("cancel this typo", 1, true) ~= nil end, "message back in compose")
T.assert(not T.text(tb):find("cancel this typo", 1, true), "interrupted message should be removed from transcript")
T.assert(S.interrupted == nil, "interrupted state should be cleared after rewind")
T.assert(T.text(tb):find("first message", 1, true), "earlier turn should stay in transcript")

T.pass("interrupted cursorless message rewound to compose box for editing")
T.done()

-- Rewind test: choices, navigation, Esc cancel, and restore.
local root = vim.env.HELLION_ROOT
local fake = vim.env.HELLION_FAKE
local T = dofile(root .. "/tests/lib.lua")
local S = T.start_hellion(root)
local driver = vim.env.HELLION_AGENT or "acp"

local tw, tb = T.win("Hellion transcript")
local cw, cb = T.win("Hellion compose")
T.assert(tw and tb and cw and cb, "windows not ready")

if driver == "acp" then
  T.wait(5000, function() return S.acp and S.acp.session_id ~= nil end, "acp session_id")

  -- Send two turns (fake agent edits a.txt each turn)
  vim.api.nvim_buf_set_lines(cb, 0, -1, false, { "first acp prompt" })
  S.send()
  T.wait(5000, function() return S.effective() == "idle" and T.find_line(tb, "Edited a.txt (turn 1)") ~= nil end, "acp turn 1")

  vim.api.nvim_buf_set_lines(cb, 0, -1, false, { "second acp prompt" })
  S.send()
  T.wait(5000, function() return S.effective() == "idle" and T.find_line(tb, "Edited a.txt (turn 2)") ~= nil end, "acp turn 2")
  T.assert(T.read_file(S.cwd .. "/a.txt") == "agent turn 2\n", "a.txt should be turn 2 before rewind")

  -- Trigger rewind on second user message
  T.goto_pat(tw, "second acp prompt")
  T.keys("x")
  T.wait(3000, function() return T.text(tb):find("Restore code and conversation", 1, true) ~= nil end, "acp rewind choices")
  local txt = T.text(tb)
  T.assert(txt:find("a.txt", 1, true), "acp rewind missing changed file list")
  T.assert(txt:find("c.txt", 1, true), "acp rewind missing c.txt (old file from the Claude extension)")
  T.assert(txt:find("d.txt  (cannot be put back", 1, true), "acp rewind should name d.txt as not put back:\n" .. txt)
  T.assert(txt:find("drops conversation", 1, true), "acp rewind missing drop preview")
  T.pass("acp: rewind choices, file list, and drop preview shown")

  -- Navigate down, then Esc to cancel
  T.keys("j")
  vim.wait(100)
  T.keys("<Esc>")
  T.wait(2000, function() return S.rewind == nil end, "acp rewind cancel")
  T.pass("acp: rewind Esc cancel works")

  -- Re-open and pick option 1 (Restore code and conversation) with <CR>
  T.goto_pat(tw, "second acp prompt")
  T.keys("x")
  T.wait(3000, function()
    local l = vim.api.nvim_win_get_cursor(tw)[1]
    local m = S.marks[l]
    return m and m.row and m.row.rewind and m.row.rewind.i == 1
  end, "acp rewind cursor on option 1")
  T.keys("<CR>")
  T.wait(4000, function() return T.text(cb):find("second acp prompt", 1, true) ~= nil end, "acp rewound text in compose")

  T.assert(T.read_file(S.cwd .. "/a.txt") == "agent turn 1\n",
    "a.txt not restored to turn 1: " .. vim.inspect(T.read_file(S.cwd .. "/a.txt")))
  T.assert(T.read_file(S.cwd .. "/c.txt") == "c.txt before turn 2\n",
    "c.txt not restored from the reported old file: " .. vim.inspect(T.read_file(S.cwd .. "/c.txt")))
  T.assert(T.read_file(S.cwd .. "/d.txt") == "d.txt after turn 2\n",
    "d.txt (snippet only) must be left alone: " .. vim.inspect(T.read_file(S.cwd .. "/d.txt")))
  T.assert(T.read_file(S.cwd .. "/new.txt") == "made by agent\n", "new.txt (turn 1) must stay")
  local log = T.read_file(fake .. "/acp.log")
  T.assert(log:find('"_session/rewind"', 1, true), "acp.log missing _session/rewind")

  -- Re-sending a different prompt after rewind must render the NEW text, not the cached old one
  vim.api.nvim_buf_set_lines(cb, 0, -1, false, { "replacement prompt after rewind" })
  S.send()
  T.wait(5000, function() return S.effective() == "idle" and T.find_line(tb, "Edited a.txt (turn 3)") ~= nil end, "acp turn 3 after rewind")
  local after_txt = T.text(tb)
  T.assert(after_txt:find("replacement prompt after rewind", 1, true), "acp: new prompt after rewind not rendered:\n" .. after_txt)
  T.assert(not after_txt:find("second acp prompt", 1, true), "acp: stale rewound prompt still rendered:\n" .. after_txt)
  T.pass("acp: rewind restored code, cut conversation, and re-sent prompt rendered fresh")

  -- Rewind to the first message: files the agent made are deleted, edits undone
  T.goto_pat(tw, "first acp prompt")
  T.keys("x")
  T.wait(3000, function() return T.text(tb):find("Restore code and conversation", 1, true) ~= nil end, "acp rewind choices (first)")
  T.assert(T.text(tb):find("new.txt  (made since, deleted)", 1, true), "new.txt should be listed for deletion:\n" .. T.text(tb))
  T.keys("1")
  T.wait(4000, function() return T.text(cb):find("first acp prompt", 1, true) ~= nil end, "acp rewound first text in compose")
  T.assert(T.read_file(S.cwd .. "/new.txt") == nil or T.read_file(S.cwd .. "/new.txt") == "",
    "new.txt should be deleted: " .. vim.inspect(T.read_file(S.cwd .. "/new.txt")))
  T.assert(vim.uv.fs_stat(S.cwd .. "/new.txt") == nil, "new.txt still exists")
  T.assert(T.read_file(S.cwd .. "/a.txt") == "initial\n", "a.txt not back to initial: " .. vim.inspect(T.read_file(S.cwd .. "/a.txt")))
  T.pass("acp: rewind to the first message deletes made files and undoes edits")
end

T.done()

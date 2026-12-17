-- Inline replies: visual/normal q, in-place float, full-span history marks,
-- intersections, dd delete, compose ref sync/jump/peek, hot reload, and send expansion.
local root = vim.env.HELLION_ROOT
local fake = vim.env.HELLION_FAKE
local T = dofile(root .. "/tests/lib.lua")
local S = T.start_hellion(root)
local api = vim.api

T.wait(5000, function() return S.acp and S.acp.session_id ~= nil end, "acp session_id")

-- Send a prompt so we have an assistant response in the transcript.
S.compose_set("hello reply test")
S.send()
T.wait(5000, function()
  local _, tb = T.win("Hellion transcript")
  return T.text(tb):find("Edited a.txt (turn 1).", 1, true) ~= nil and S.effective() == "idle"
end, "assistant response")

local function find_buf_line(buf, pat)
  for i, l in ipairs(api.nvim_buf_get_lines(buf, 0, -1, false)) do
    local s, e = l:find(pat, 1, true)
    if s then return i, s - 1, e end
  end
  return nil
end

local function hist_marks()
  local ns = api.nvim_get_namespaces()["hellion_replies_hist"]
  return ns and api.nvim_buf_get_extmarks(S.buf, ns, 0, -1, { details = true }) or {}
end

local function has_hl(marks, group)
  for _, m in ipairs(marks) do
    if m[4] and m[4].hl_group == group then return true end
  end
  return false
end

local function has_badge(marks, text)
  for _, m in ipairs(marks) do
    for _, chunk in ipairs((m[4] and m[4].virt_text) or {}) do
      if chunk[1]:find(text, 1, true) then return true end
    end
  end
  return false
end

local function feed(keys)
  local tc = api.nvim_replace_termcodes(keys, true, false, true)
  api.nvim_feedkeys(tc, "mx", false)
end

-- 1. Visual `q` on "Edited a.txt" -> opens float, type reply, Esc+Esc saves and stays in history.
api.nvim_set_current_win(S.win)
local line_idx, col_start = find_buf_line(S.buf, "Edited a.txt")
T.assert(line_idx ~= nil, "assistant line not found")
api.nvim_win_set_cursor(S.win, { line_idx, col_start })
feed("v11lq")
T.assert(api.nvim_get_current_win() ~= S.win and api.nvim_get_current_win() ~= S.compose_win,
  "expected reply float to open on visual q")
local fbuf = api.nvim_get_current_buf()
api.nvim_buf_set_lines(fbuf, 0, -1, false, { "first reply text" })
feed("<Esc><Esc>")

T.assert(api.nvim_get_current_win() == S.win, "expected focus back in transcript after closing float")
T.assert(S.anim and S.anim.effects and S.anim.effects.replies ~= nil, "expected replies effect registered in S.anim")
T.wait(1000, function() return has_hl(hist_marks(), "HellionReplyMark") end, "reply dim fade to settle")
local hm = hist_marks()
T.assert(has_badge(hm, "↪1"), "expected ↪1 badge in history")
local comp_lines = api.nvim_buf_get_lines(S.compose_buf, 0, -1, false)
T.assert(comp_lines[1] == "↪1" and comp_lines[2] == "first reply text",
  "unexpected compose lines after visual q:\n" .. table.concat(comp_lines, "\n"))
T.pass("visual q creates full-span history mark and compact compose ref")

-- 2. Normal `q` over the marked section opens it for edit and updates in place.
api.nvim_win_set_cursor(S.win, { line_idx, col_start + 1 })
feed("q")
local ebuf = api.nvim_get_current_buf()
T.assert(api.nvim_buf_get_lines(ebuf, 0, -1, false)[1] == "first reply text",
  "normal q did not pre-fill existing reply")
api.nvim_buf_set_lines(ebuf, 0, -1, false, { "edited reply text" })
feed("<C-s>")
comp_lines = api.nvim_buf_get_lines(S.compose_buf, 0, -1, false)
T.assert(comp_lines[1] == "↪1" and comp_lines[2] == "edited reply text" and #comp_lines == 2,
  "normal q edit did not update compose in place:\n" .. table.concat(comp_lines, "\n"))
T.pass("normal q on marked section edits existing reply in place")

-- 3. Visual `q` overlapping the first selection creates a second intersecting ref (#2).
line_idx, col_start = find_buf_line(S.buf, "Edited a.txt")
api.nvim_win_set_cursor(S.win, { line_idx, col_start + 6 })
feed("v9lq")
local fbuf2 = api.nvim_get_current_buf()
api.nvim_buf_set_lines(fbuf2, 0, -1, false, { "second overlapping reply" })
feed("<Esc><Esc>")
hm = hist_marks()
T.assert(has_badge(hm, "↪1") and has_badge(hm, "↪2"), "expected both ↪1 and ↪2 badges on overlapping refs")
comp_lines = api.nvim_buf_get_lines(S.compose_buf, 0, -1, false)
T.assert(table.concat(comp_lines, "\n"):find("↪2\nsecond overlapping reply", 1, true) ~= nil,
  "expected ↪2 in compose:\n" .. table.concat(comp_lines, "\n"))
T.pass("visual q allows intersecting selections as separate refs")

-- 4. Passive sync + jump + peek from compose.
api.nvim_set_current_win(S.compose_win)
api.nvim_win_set_cursor(S.compose_win, { 1, 0 })
api.nvim_exec_autocmds("CursorMoved", { buffer = S.compose_buf })
T.wait(1000, function() return has_hl(hist_marks(), "HellionReplyMarkActive") end, "passive sync focus fade to settle")

-- Peek full quote from compose.
S.peek_here()
local pwin = api.nvim_get_current_win()
T.assert(pwin ~= S.compose_win and pwin ~= S.win, "expected peek float for reply quote")
T.assert(table.concat(api.nvim_buf_get_lines(api.nvim_get_current_buf(), 0, -1, false), "\n"):find("Edited a.txt", 1, true) ~= nil,
  "peek float missing quoted text")
feed("q")
T.assert(api.nvim_get_current_win() == S.compose_win, "expected focus back in compose after closing peek")

-- <CR> on ↪1 jumps to history.
api.nvim_win_set_cursor(S.compose_win, { 1, 0 })
feed("<CR>")
T.assert(api.nvim_get_current_win() == S.win, "expected <CR> on ↪1 to jump to history")
T.pass("passive sync, peek, and jump work")

-- 5. `dd` in history deletes the reply under cursor from both history and compose.
api.nvim_win_set_cursor(S.win, { line_idx, col_start + 12 }) -- inside ref 2 only
feed("dd")
hm = hist_marks()
T.assert(has_badge(hm, "↪1") and not has_badge(hm, "↪2"), "expected dd to remove ↪2 and keep ↪1")
comp_lines = api.nvim_buf_get_lines(S.compose_buf, 0, -1, false)
T.assert(not table.concat(comp_lines, "\n"):find("↪2", 1, true)
  and not table.concat(comp_lines, "\n"):find("second overlapping reply", 1, true),
  "expected dd to remove ref 2 and its reply from compose:\n" .. table.concat(comp_lines, "\n"))
T.pass("dd in history deletes reply from both history and compose")

-- 5b. New replies append in creation order (respecting existing compose text),
-- and deleting ↪N in compose drops its history marker while leaving reply as plain text.
api.nvim_set_current_win(S.win)
local user_line = find_buf_line(S.buf, "hello reply test")
T.assert(user_line ~= nil, "earlier user line not found")
api.nvim_win_set_cursor(S.win, { user_line, 0 })
feed("q")
local fbuf3 = api.nvim_get_current_buf()
api.nvim_buf_set_lines(fbuf3, 0, -1, false, { "earlier line reply" })
feed("<C-s>")
comp_lines = api.nvim_buf_get_lines(S.compose_buf, 0, -1, false)
-- Creation order: ref 2 (reusing deleted id 2, even though on an earlier line) appends AFTER ref 1.
T.assert(comp_lines[1] == "↪1" and comp_lines[2] == "edited reply text"
  and comp_lines[4] == "↪2" and comp_lines[5] == "earlier line reply",
  "expected ref 2 appended after ref 1 in creation order:\n" .. table.concat(comp_lines, "\n"))
-- Delete ↪1 in compose: ref 2 renumbers to ↪1 in both compose and history, and ref 1's reply stays plain text.
api.nvim_buf_set_lines(S.compose_buf, 0, 1, false, {})
api.nvim_exec_autocmds("TextChanged", { buffer = S.compose_buf })
T.assert(not has_badge(hist_marks(), "↪2") and has_badge(hist_marks(), "↪1"),
  "expected deleting ↪1 to renumber ↪2 -> ↪1 in history")
comp_lines = api.nvim_buf_get_lines(S.compose_buf, 0, -1, false)
T.assert(comp_lines[1] == "edited reply text" and comp_lines[3] == "↪1" and comp_lines[4] == "earlier line reply",
  "expected ref 1 reply as plain text and ref 2 renumbered to ↪1:\n" .. table.concat(comp_lines, "\n"))
-- Clean up and restore a clean ref 1 on "Edited a.txt" for reload/send tests.
S.replies_clear()
api.nvim_buf_set_lines(S.compose_buf, 0, -1, false, { "" })
api.nvim_set_current_win(S.win)
api.nvim_win_set_cursor(S.win, { line_idx, col_start })
feed("v11lq")
api.nvim_buf_set_lines(api.nvim_get_current_buf(), 0, -1, false, { "edited reply text" })
feed("<C-s>")
T.pass("creation-order appending, sequential renumbering on removal, and compose ref deletion work")

-- 6. Hot reload state round-trip preserves refs and marks.
local st = S.compose_state()
S.replies_clear()
T.assert(#hist_marks() == 0, "expected marks cleared")
S.compose_restore(st)
T.assert(has_badge(hist_marks(), "↪1"), "expected ↪1 restored after compose_restore")
T.pass("compose_state/compose_restore preserves inline replies")

-- 7. Send expands ↪1 into markdown blockquote and clears marks.
local log_before = #T.read_file(fake .. "/acp.log")
S.send()
T.wait(5000, function() return #T.read_file(fake .. "/acp.log") > log_before end, "expanded prompt sent")
local sent_chunk = T.read_file(fake .. "/acp.log"):sub(log_before + 1)
T.assert(sent_chunk:find("> Edited a.txt", 1, true) ~= nil
  and sent_chunk:find("edited reply text", 1, true) ~= nil,
  "expected expanded blockquote + reply in session/prompt:\n" .. sent_chunk)
T.assert(#hist_marks() == 0, "expected history marks cleared after send")
T.pass("send expands refs to blockquotes and clears marks")

-- 8. Sent user message renders quotes dynamically (collapsed ↪ by default, <CR> expands/collapses).
T.wait(5000, function()
  return T.text(S.buf):find("↪ Edited a.txt", 1, true) ~= nil
end, "collapsed quote row in user prompt")
T.assert(not T.text(S.buf):find("> Edited a.txt", 1, true), "raw > quote should not appear in rendered user prompt")
local qline = find_buf_line(S.buf, "↪ Edited a.txt")
T.assert(qline ~= nil, "collapsed quote row line not found")
api.nvim_set_current_win(S.win)
api.nvim_win_set_cursor(S.win, { qline, 0 })
feed("<CR>")
T.wait(1000, function()
  local t = T.text(S.buf)
  return t:find("↴ quote", 1, true) ~= nil and t:find("│ Edited a.txt", 1, true) ~= nil and not next(S.folds or {})
end, "animated quote expand to settle")
feed("<CR>")
T.wait(1000, function()
  local t = T.text(S.buf)
  return t:find("↪ Edited a.txt", 1, true) ~= nil and not t:find("│ Edited a.txt", 1, true) and not next(S.folds or {})
end, "animated quote collapse to settle")
T.pass("sent prompt quotes collapse by default and animate with <CR>")

T.done()

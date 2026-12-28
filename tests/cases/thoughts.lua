-- Thoughts: collapsed by default (even while live), collapsible with <CR>/za,
-- folded into adjacent tool call groups, and never yanked with the answer.
-- Optional S.thought_live = true preserves live-streaming expansion and spine
-- wave roll-up. Also verifies finished tools never stay stuck as "running".
local root = vim.env.HELLION_ROOT
local T = dofile(root .. "/tests/lib.lua")
local S = T.start_hellion(root)
local api = vim.api

local tw, tb = T.win("Hellion transcript")
local cw, cb = T.win("Hellion compose")
T.assert(tw and tb and cw and cb, "windows not ready")
T.wait(5000, function() return S.acp and S.acp.session_id ~= nil end, "acp session_id")

-- 1. Standalone thought (default collapsed mode): stays collapsed while live
-- and once settled, showing "∴ Thought  <preview>" without expanding the body
api.nvim_buf_set_lines(cb, 0, -1, false, { "thinkonly" })
S.send()
T.wait(2000, function() return S.tail_live == "thought" and T.find_line(tb, "∴ Thinking") ~= nil end, "collapsed live thought")
T.assert(T.find_line(tb, "Second line of thought.") == nil, "live thought should stay collapsed by default:\n" .. T.text(tb))
local bot_row = ""
for _, c in ipairs(S.row_chunks("*") or {}) do bot_row = bot_row .. c[1] end
T.assert(bot_row:find("∴", 1, true) and bot_row:find("Thinking", 1, true),
  "bottom mode should show ∴ Thinking on bottom row: " .. bot_row)
T.wait(3000, function() return S.effective() == "idle" and T.find_line(tb, "Here is the clean answer.") ~= nil end, "answer")
T.assert(S.tail_live == nil, "tail_live clears once finished")
T.assert(S.marks[api.nvim_buf_line_count(tb)].kind == "working", "dedicated bottom done row stays anchored")
T.assert(T.find_line(tb, "Second line of thought.") == nil, "folded thought body should be hidden:\n" .. T.text(tb))
local folded_l = T.find_line(tb, "∴ Thought")
T.assert(folded_l ~= nil, "folded thought row missing:\n" .. T.text(tb))
local folded_txt = api.nvim_buf_get_lines(tb, folded_l - 1, folded_l, false)[1]
T.assert(folded_txt:find("Planning the reply", 1, true), "folded thought should show preview: " .. folded_txt)
T.pass("thought: collapsed by default while live and after settling to ∴ Thought")

-- 2. <CR>/za unfolds and refolds; gy copies only the thought / only the answer
api.nvim_set_current_win(tw)
-- unfold with <CR>
api.nvim_win_set_cursor(tw, { folded_l, 0 })
T.keys("<CR>")
T.wait(1000, function() return T.find_line(tb, "Second line of thought.") ~= nil end, "unfold thought")
local th_line = T.find_line(tb, "∵ Thought")
T.assert(th_line ~= nil, "unfolded thought header missing:\n" .. T.text(tb))
-- gy on the thought copies the thought
api.nvim_win_set_cursor(tw, { th_line, 0 })
T.keys("gy")
T.wait(500, function() return vim.fn.getreg("+"):find("Second line of thought", 1, true) ~= nil end, "yank thought")
-- gy on the answer skips the thought
api.nvim_win_set_cursor(tw, { T.find_line(tb, "Here is the clean answer."), 0 })
T.keys("gy")
T.wait(500, function() return vim.fn.getreg("+") == "Here is the clean answer." end, "yank answer without thought")
-- refold with za
api.nvim_win_set_cursor(tw, { th_line, 0 })
T.keys("za")
T.wait(1000, function() return T.find_line(tb, "Second line of thought.") == nil end, "refold thought")
T.pass("thought: toggles with <CR>/za and stays out of answer yank")

-- 2b. Optional live-expanded top mode: draws ∵ Thinking at top while keeping steady working row
S.thought_live = true
S.thought_bottom = false
api.nvim_buf_set_lines(cb, 0, -1, false, { "thinkonly" })
S.send()
T.wait(2000, function() return S.tail_live == "thought" and T.find_line(tb, "∵ Thinking") ~= nil end, "top mode live thought")
local top_row = ""
for _, c in ipairs(S.row_chunks("*") or {}) do top_row = top_row .. c[1] end
T.assert(top_row:find("working", 1, true) and not top_row:find("thinking", 1, true),
  "top mode should keep steady working row without duplicate thinking suffix: " .. top_row)
T.wait(3000, function() return S.effective() == "idle" end, "top mode answer")
S.thought_bottom = true
S.thought_live = false
T.pass("thought: optional live-expanded top mode keeps ∵ Thinking at top with steady working row")

-- 3. Thoughts around tool calls: leading, between-tools, and trailing thoughts
-- all fold into the adjacent work bar (no sandwiching thoughts, no screen jump
-- when a live thought follows a tool), and finished tools never stay "running"
api.nvim_buf_set_lines(cb, 0, -1, false, { "thinktools" })
S.send()
T.wait(3000, function() return S.effective() == "idle" and T.find_line(tb, "All done with tools.") ~= nil end, "thinktools turn")
local work_l = T.find_line(tb, "work · 2 steps")
T.assert(work_l ~= nil, "work bar missing:\n" .. T.text(tb))
local work_txt = api.nvim_buf_get_lines(tb, work_l - 1, work_l, false)[1]
T.assert(work_txt:find("3 thoughts", 1, true), "all 3 adjacent thoughts should fold into work bar: " .. work_txt)
T.assert(not work_txt:find("running", 1, true), "finished turn must not say running: " .. work_txt)
T.assert(T.find_line(tb, "First thought before tools.") == nil, "leading thought should fold inside work bar:\n" .. T.text(tb))
T.assert(T.find_line(tb, "Final thought after tools.") == nil, "trailing thought should fold inside work bar:\n" .. T.text(tb))
T.assert(T.find_line(tb, "Second thought between tools.") == nil, "between-tools thought should fold inside work bar:\n" .. T.text(tb))
-- Unfold work bar: nested thoughts are collapsed by default inside the group (showing previews)
api.nvim_win_set_cursor(tw, { work_l, 0 })
T.keys("<CR>")
T.wait(1000, function() return T.find_line(tb, "Final thought after tools.") ~= nil end, "work group opened")
T.assert(T.find_line(tb, "First thought before tools.") ~= nil and T.find_line(tb, "Second thought between tools.") ~= nil,
  "all 3 thoughts should appear inside the opened work group")
T.pass("thought + tools: adjacent thoughts collapse into work bar, no stuck running tool")

-- 3b. A live thought after a tool call joins the work block and leaves it as it
-- was: folded by default, open if you opened it
S.items[#S.items + 1] = { kind = "user", id = "u-live-th", ts = "15:58", text = "live check" }
S.items[#S.items + 1] = { kind = "tool", id = "lt-1", ts = "15:58", name = "Read", hint = "a.lua", output = { lang = "", body = "ok" } }
S.items[#S.items + 1] = { kind = "thought", id = "lth-1", ts = "15:58", text = "Thinking about next step.", live = true }
S.redraw()
T.assert(T.find_line(tb, "▸ work · 1 step · 1 thought") ~= nil, "the work block should start folded:\n" .. T.text(tb))
T.assert(not T.find_line(tb, "Thinking about next step."), "a live thought stays in the folded block:\n" .. T.text(tb))
S.work_open["work:u-live-th"] = true
S.redraw()
S.items[#S.items].text = S.items[#S.items].text .. " And more."
S.redraw()
T.assert(T.find_line(tb, "▾ work · 1 step · 1 thought") ~= nil, "an open block should stay open while a thought grows:\n" .. T.text(tb))
S.work_open["work:u-live-th"] = nil
T.pass("a live thought after a tool leaves the block folded or open, as it was")

-- 4. Running tool at the end keeps the dedicated bottom working row anchored,
-- omitting the duplicate tool activity suffix; when something sits below it,
-- the activity suffix returns
local live_tool = { kind = "tool", id = "live-t1", ts = "15:58", name = "Bash", hint = "sleep 5" }
S.items[#S.items + 1] = live_tool
S.hook = { state = "working", since = os.time() - 3, activity = "Bash · sleep 5", updated = os.time() }
S.redraw()
T.assert(S.tail_live == "tool", "tail_live should note running tool")
T.assert(S.marks[api.nvim_buf_line_count(tb)].kind == "working", "dedicated bottom working row stays anchored below running tool")
local tool_row = ""
for _, c in ipairs(S.row_chunks("*") or {}) do tool_row = tool_row .. c[1] end
T.assert(tool_row:find("working", 1, true) and not tool_row:find("sleep 5", 1, true),
  "bottom row should omit redundant tool activity when tool is right above: " .. tool_row)
local held = { kind = "pending", id = "held-1", ts = "15:58", text = "queued after tool" }
S.items[#S.items + 1] = held
S.redraw()
T.assert(S.tail_live == nil, "tail_live clears when something sits below running tool")
local held_row = ""
for _, c in ipairs(S.row_chunks("*") or {}) do held_row = held_row .. c[1] end
T.assert(held_row:find("sleep 5", 1, true), "bottom row restores activity when tool is not right above: " .. held_row)
T.pass("running tool: bottom row stays anchored and de-duplicates activity")

T.done()

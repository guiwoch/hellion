-- The status row at the end of the history: every agent state lives in it,
-- the last end of work stays there (done, or interrupted with an x), and the
-- rule above the compose box holds none of it.
local root = vim.env.HELLION_ROOT
local T = dofile(root .. "/tests/lib.lua")
local S = T.start_hellion(root)

local tw, tb = T.win("Hellion transcript")
local cw, cb = T.win("Hellion compose")
T.assert(tw and tb and cw and cb, "windows not ready")
T.wait(5000, function() return S.acp and S.acp.session_id ~= nil end, "acp session_id")

local function row_text()
  local chunks = S.row_chunks("*")
  if not chunks then return nil end
  local out = {}
  for _, c in ipairs(chunks) do out[#out + 1] = c[1] end
  return table.concat(out)
end
local function rule()
  return vim.api.nvim_eval_statusline(vim.wo[S.win].statusline, { winid = S.win, maxwidth = 9999 }).str
end
local function last_is_row()
  local m = S.marks[vim.api.nvim_buf_line_count(tb)]
  return m and m.kind == "working"
end

-- 1. Work ends: the row stays as "done", the rule says nothing of it
vim.api.nvim_buf_set_lines(cb, 0, -1, false, { "go" })
S.send()
T.wait(3000, function() return S.effective() == "idle" and T.find_line(tb, "Edited a.txt") ~= nil end, "turn")
T.wait(1000, function() return row_text() ~= nil end, "row after the turn")
T.assert(row_text():find("done", 1, true) and row_text():find("✓", 1, true), "done row: " .. tostring(row_text()))
T.assert(last_is_row(), "the done row is the last line of the history")
T.assert(not rule():find("idle", 1, true) and not rule():find("last turn", 1, true), "rule still shows idle: " .. rule())
T.pass("done: the row stays at the end, the rule holds no state")

-- 2. A new turn makes it working again: one row, not two
vim.api.nvim_buf_set_lines(cb, 0, -1, false, { "slow one" })
S.send()
T.wait(2000, function() return S.effective() == "working" end, "working")
T.assert(row_text():find("working", 1, true), "working row: " .. tostring(row_text()))
local n = 0
for l = 1, vim.api.nvim_buf_line_count(tb) do
  if S.marks[l] and S.marks[l].kind == "working" then n = n + 1 end
end
T.assert(n == 1, "one status row, got " .. n)
T.wait(4000, function() return S.effective() == "idle" end, "turn end")
T.assert(row_text():find("done", 1, true), "done again")
T.pass("a new turn turns the row back into working, then done")

-- 3. Interrupted (the key the user presses): an x, with the time
vim.api.nvim_buf_set_lines(cb, 0, -1, false, { "slow two" })
S.send()
T.wait(2000, function() return S.effective() == "working" end, "working 2")
require("hellion.contract").action(S, "interrupt")()
T.wait(4000, function() return S.effective() == "idle" end, "turn end 2")
T.assert(row_text():find("✗", 1, true) and row_text():find("interrupted", 1, true), "interrupted row: " .. tostring(row_text()))
-- and the next work starts clean
vim.api.nvim_buf_set_lines(cb, 0, -1, false, { "slow three" })
S.send()
T.wait(2000, function() return S.effective() == "working" end, "working 3")
T.assert(row_text():find("working", 1, true), "working row")
T.wait(4000, function() return S.effective() == "idle" end, "turn end 3")
T.assert(row_text():find("✓", 1, true) and not row_text():find("interrupted", 1, true), "done after an interrupted one: " .. tostring(row_text()))
T.pass("interrupted: the row says so, with an x; the next work is done again")

-- 5. Waiting and answering are the row's too
S.hook = { state = "waiting", since = os.time(), activity = "Bash", updated = os.time() }
T.assert(row_text():find("waiting for you", 1, true), "waiting row: " .. tostring(row_text()))
T.assert(not rule():find("waiting", 1, true), "rule shows waiting: " .. rule())
S.hook = { state = "working", since = os.time(), activity = "compacting", updated = os.time() }
T.assert(row_text():find("compacting", 1, true), "compacting row: " .. tostring(row_text()))
T.pass("waiting and compacting show in the row, not on the rule")

-- 5b. A rewind cuts the history back: the end of the work it removed is gone
S.hook = { state = "idle", activity = "", last_turn = 3, updated = os.time() }
T.assert(row_text() ~= nil, "row before the cut")
local items = S.items
local last = table.remove(items)
T.assert(row_text() == nil, "no row once the history is cut back")
items[#items + 1] = last
S.end_stamp = nil
T.pass("a rewind removes the end-of-work row")

-- 6. Nothing to report until work ends in this viewer
S.hook = { state = "idle", activity = "" }
T.assert(row_text() == nil, "no row without finished work")
T.pass("no done row before any work ends")

-- 7. A compaction: while it runs, its trigger is on the row and no divider is
-- drawn; when it is done, the divider shows its sizes and the row says done
vim.api.nvim_buf_set_lines(cb, 0, -1, false, { "compactme" })
S.send()
T.wait(3000, function() return S.effective() == "working" and (S.hook.activity == "compacting") end, "compacting")
T.wait(2000, function() return row_text() and row_text():find("by you", 1, true) end, "trigger on the row")
T.assert(row_text():find("compacting", 1, true), "compacting row: " .. tostring(row_text()))
T.assert(not T.find_line(tb, "Compacted"), "no divider while it runs:\n" .. T.text(tb))
T.wait(4000, function() return S.effective() == "idle" and T.find_line(tb, "Compacted") ~= nil end, "divider after")
T.assert(T.find_line(tb, "ctx 120k → 30k tok"), "sizes on the divider:\n" .. T.text(tb))
T.assert(row_text():find("done", 1, true), "done after: " .. tostring(row_text()))
T.pass("compaction: its info is on the row while it runs, the divider comes when done")

-- 8. Usage limit / prompt error: lives in the status row in red with an x,
-- not duplicated as plain assistant text above "✓ done"
vim.api.nvim_buf_set_lines(cb, 0, -1, false, { "hitlimit" })
S.send()
T.wait(3000, function() return S.effective() == "idle" and S.hook.error ~= nil end, "limit error")
T.assert(row_text():find("✗", 1, true) and row_text():find("5-hour limit", 1, true),
  "error row: " .. tostring(row_text()))
T.assert(not row_text():find("done", 1, true), "must not say done on error: " .. tostring(row_text()))
local err_hl = false
for _, c in ipairs(S.row_chunks("*") or {}) do
  if c[1]:find("5-hour limit", 1, true) and c[2] == "DiagnosticError" then err_hl = true end
end
T.assert(err_hl, "limit message should use error highlight: " .. vim.inspect(S.row_chunks("*")))
T.assert(not T.find_line(tb, "5-hour limit"), "duplicate assistant text should not remain:\n" .. T.text(tb))
T.pass("usage limit: shown in red with x in the status row, no duplicate prose")

-- 9. Non-error stopReasons (refusal, max_tokens) show as red x instead of done
vim.api.nvim_buf_set_lines(cb, 0, -1, false, { "stoprefuse" })
S.send()
T.wait(3000, function() return S.effective() == "idle" and S.hook.error == "refused" end, "refusal")
T.assert(row_text():find("✗", 1, true) and row_text():find("refused", 1, true), "refusal row: " .. tostring(row_text()))
vim.api.nvim_buf_set_lines(cb, 0, -1, false, { "stopmaxtok" })
S.send()
T.wait(3000, function() return S.effective() == "idle" and S.hook.error == "max tokens reached" end, "max_tokens")
T.assert(row_text():find("✗", 1, true) and row_text():find("max tokens reached", 1, true), "max_tokens row: " .. tostring(row_text()))
T.pass("stopReason: refusal and max_tokens show in red with x")

-- 10. Long error text truncates to fit the window so elapsed/tokens stay visible
S.hook = { state = "idle", activity = "", last_turn = 21, error = string.rep("very long error detail ", 15), updated = os.time() }
local rt = row_text()
T.assert(rt:find("…", 1, true) and rt:find("21s", 1, true), "truncated row should keep elapsed: " .. tostring(rt))
T.assert(vim.fn.strdisplaywidth(rt) <= vim.api.nvim_win_get_width(S.win) - 2,
  "row wider than window: " .. vim.fn.strdisplaywidth(rt))
T.pass("status row: long error truncates cleanly without clipping elapsed time")

-- 11. Held message on a non-steering agent is restored to the compose box if the turn errors
local prev_steer = S.acp.steering
S.acp.steering = false
vim.api.nvim_buf_set_lines(cb, 0, -1, false, { "slowlimit hitlimit" })
S.send()
T.wait(2000, function() return S.effective() == "working" end, "slowlimit working")
vim.api.nvim_buf_set_lines(cb, 0, -1, false, { "follow up after limit" })
S.send()
T.wait(3000, function() return S.effective() == "idle" and S.hook.error ~= nil end, "slowlimit errored")
local restored = table.concat(vim.api.nvim_buf_get_lines(cb, 0, -1, false), "\n")
T.assert(restored == "follow up after limit", "held message should be restored to compose: " .. vim.inspect(restored))
S.acp.steering = prev_steer
T.pass("held message: restored to compose box when the running turn errors")

T.done()

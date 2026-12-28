-- agy's ways: what the features report says of it, its usage from `agy usage`,
-- a message sent mid-turn held until the turn ends (no steering), and its
-- questions (agy's form: q1 + q1_other, the question in the title).
vim.env.FAKE_PROFILE = "agy"
local root = vim.env.HELLION_ROOT
local fake = vim.env.HELLION_FAKE
local T = dofile(root .. "/tests/lib.lua")
local S = T.start_hellion(root)
local contract = require("hellion.contract")

local tw, tb = T.win("Hellion transcript")
local cw, cb = T.win("Hellion compose")
T.assert(tw and tb and cw and cb, "windows not ready")
T.wait(5000, function() return S.acp and S.acp.session_id ~= nil end, "acp session_id")

-- 1. Every difference from Claude is said, none claimed
local _, problems = contract.report(S)
T.assert(#problems == 0, "conformance problems: " .. table.concat(problems, "; "))
local want = {
  background = "native", tasks = "native", stop_task = "native", stop_agents = "native",
  pastes = "native", compaction = "native", rewind = "partial", steer = "partial",
  questions = "ok", usage = "ok", voice = "gap",
}
for id, state in pairs(want) do
  local _, why, got = contract.can(S, id)
  T.assert(got == state, ("%s: want %s, got %s (%s)"):format(id, state, tostring(got), tostring(why)))
end
T.pass("agy: features report says what agy does itself and what is limited")

-- a key for something agy does itself says so, not as a warning
local notes = T.capture_notify()
contract.action(S, "background")()
T.assert(notes[#notes] and notes[#notes].msg:find("not needed with", 1, true),
  "background on agy should say it is not needed: " .. vim.inspect(notes[#notes]))
T.pass("agy: <leader>ab says agy backgrounds commands itself")

-- 2. Usage from `agy usage --json`: the group of the model in use is the plan
T.wait(4000, function() return S.acp.quota ~= nil end, "agy usage")
local plan
for _, p in ipairs(S.acp.quota) do if p.poolId == "plan" then plan = p end end
T.assert(plan and plan.label == "Gemini Models", "plan should be the Gemini group: " .. vim.inspect(S.acp.quota))
local five
for _, m in ipairs(plan.meters) do if m.meterId == "five_hour" then five = m end end
T.assert(five and math.floor(five.usedPercent + 0.5) == 3, "5-hour limit should be 3% used: " .. vim.inspect(five))
T.pass("agy: usage read from agy usage, the plan from the model's group")

-- 3. A message sent mid-turn waits: never a second prompt while one runs
local function prompts()
  local n = 0
  for line in T.read_file(fake .. "/acp.log"):gmatch("[^\n]+") do
    if line:find('"session/prompt"', 1, true) then n = n + 1 end
  end
  return n
end
vim.api.nvim_buf_set_lines(cb, 0, -1, false, { "a slow one" })
S.send()
T.wait(2000, function() return (S.acp.inflight or 0) == 1 end, "first prompt in flight")
vim.api.nvim_buf_set_lines(cb, 0, -1, false, { "then this" })
S.send()
T.assert(S.acp.inflight == 1, "a second prompt went while the first ran")
local held = false
for _, it in ipairs(S.acp.main) do if it.held then held = true end end
T.assert(held, "the mid-turn message should be held")
T.wait(2000, function()
  for _, m in pairs(S.marks) do if m.item and m.item.held then return true end end
  return false
end, "held message drawn below the turn")
T.wait(5000, function()
  return S.effective() == "idle" and T.find_line(tb, "Got: then this") ~= nil
end, "held message sent after the turn")
T.assert(prompts() == 2, "want 2 prompts, got " .. prompts())
T.pass("agy: a mid-turn message is held, then sent as the next turn")

-- 4. agy's question: one question (the title), Red/Blue, no separate "Other"
vim.api.nvim_buf_set_lines(cb, 0, -1, false, { "ask me" })
S.send()
local item
T.wait(4000, function()
  for _, it in ipairs(S.acp.main) do if it.ask and not it.ask.permission and S.acp.asks[it.id] then item = it end end
  return item ~= nil
end, "agy question shown")
local qs = item.ask.questions
T.assert(#qs == 1, "q1_other must not be a question of its own: " .. vim.inspect(qs))
T.assert(qs[1].question == "Which color?", "question text from the title: " .. vim.inspect(qs[1]))
T.assert(#qs[1].options == 2 and qs[1].options[1].label == "Red", "options: " .. vim.inspect(qs[1].options))
T.assert(T.find_line(tb, "ask_question") == nil, "companion ask_question tool should be merged into Ask card:\n" .. T.text(tb))
T.goto_pat(tw, "Red")
T.keys("<CR>")
T.wait(4000, function() return T.find_line(tb, "Answer:") ~= nil end, "agy answer")
local reply = T.read_file(fake .. "/acp.log"):match('{"reply": (.-)}\n')
T.assert(reply and reply:find('"q1": "1"', 1, true), "answer should be q1 = 1: " .. tostring(reply))
T.pass("agy: its question answered in the transcript")

T.done()

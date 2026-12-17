-- A message sent while Claude works waits, grey, in the queued section at the
-- end until Claude takes it in (_hellion/steer_taken, from Hellion's
-- "steered" extension of its adapter); then it lands in the history there.
vim.env.FAKE_STEER = "1"
local root = vim.env.HELLION_ROOT
local T = dofile(root .. "/tests/lib.lua")
local S = T.start_hellion(root)
local api = vim.api

local tw, tb = T.win("Hellion transcript")
local cw, cb = T.win("Hellion compose")
T.assert(tw and tb and cw and cb, "windows not ready")
T.wait(5000, function() return S.acp and S.acp.session_id ~= nil end, "acp session_id")
T.assert(S.acp.steering and S.acp.ext.steered, "the fake should steer, with the steered extension")

api.nvim_buf_set_lines(cb, 0, -1, false, { "steer test" })
S.send()
T.wait(3000, function() return T.find_line(tb, "sleep 5") ~= nil end, "the long tool call")

-- 1. Sent while it works: queued at the end, not yet in the history
api.nvim_buf_set_lines(cb, 0, -1, false, { "and also this" })
S.send()
local item
T.wait(2000, function()
  for _, it in ipairs(S.acp.main) do if it.steer_id then item = it end end
  return item ~= nil
end, "the steer answered with its id")
T.assert(item.kind == "pending", "before Claude takes it in it waits: " .. item.kind)
local function line_of(pat) return T.find_line(tb, pat) or 0 end
T.assert(line_of("and also this") > line_of("sleep 5"), "queued below the running tool call")
local m = S.marks[line_of("and also this")]
T.assert(m and m.kind == "queued" and m.item.kind == "pending", "drawn as waiting: " .. vim.inspect(m and m.item.kind))
T.pass("steer: queued at the end until Claude takes it in")

-- 2. Taken in: it lands in the history, after the tool call, before what follows
T.wait(4000, function() return S.effective() == "idle" and T.find_line(tb, "Took your message in") ~= nil end, "turn end")
T.assert(item.kind == "queued", "after Claude took it in: " .. item.kind)
local pos = {}
for i, it in ipairs(S.acp.main) do
  if it == item then pos.msg = i end
  if it.kind == "tool" and it.id == "long" then pos.tool = i end
  if it.kind == "text" and it.text:find("Took your message", 1, true) then pos.answer = i end
end
T.assert(pos.tool < pos.msg and pos.msg < pos.answer,
  ("it should land between the tool call and the answer: %s"):format(vim.inspect(pos)))
T.assert(line_of("sleep 5") < line_of("and also this") and line_of("and also this") < line_of("Took your message"),
  "drawn in that order")
T.pass("steer: taken in, it lands in the history where Claude took it")

T.done()

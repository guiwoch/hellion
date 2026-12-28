-- Questions and approvals next to the work block: what a question asks about
-- is never folded away, and a waiting approval is always in plain sight.
local root = vim.env.HELLION_ROOT
local T = dofile(root .. "/tests/lib.lua")
local S = T.start_hellion(root)
local _, tb = T.win("Hellion transcript")
T.wait(5000, function() return S.acp and S.acp.session_id ~= nil end, "acp session_id")

local n = 0
local function id() n = n + 1; return "x" .. n end
local function text(s) return { kind = "text", id = id(), ts = "10:00", text = s } end
local function tool(hint) return { kind = "tool", id = id(), ts = "10:00", name = "Bash", hint = hint, output = { body = "ok", lang = "" } } end
local function ask(permission, answered)
  return { kind = "tool", id = id(), ts = "10:00", name = permission and "Approve" or "AskUserQuestion", hint = "card",
    output = answered and { body = "Yes", lang = "" } or nil,
    ask = { permission = permission, title = permission and "APPROVAL CARD" or "QUESTION CARD",
      questions = { { header = "", question = "Go on?", multi = false, options = { { label = "Yes", description = "" } } } } } }
end
local function show(body)
  S.items = { { kind = "user", id = id(), ts = "10:00", text = "hi" } }
  vim.list_extend(S.items, body)
  S.swaps, S.work_open = {}, {}
  S.invalidate(true)
  S.redraw()
  return table.concat(vim.api.nvim_buf_get_lines(tb, 0, -1, false), "\n")
end
local function blocks(s) return select(2, s:gsub("▸ work", "")) end

local s = show({ text("NARRATION ONE"), tool("a"), text("THE PROPOSAL"), ask(false, true), tool("b"), text("NARRATION TWO"), tool("c"), text("THE ANSWER") })
local p, q, a = s:find("THE PROPOSAL", 1, true), s:find("Ask", 1, true), s:find("THE ANSWER", 1, true)
T.assert(p and q and a and p < q and q < a, "proposal, question, answer should all show, in order:\n" .. s)
T.assert(not s:find("NARRATION", 1, true), "narrations before them fold:\n" .. s)
T.assert(blocks(s) == 2, "a question splits the work in two:\n" .. s)
T.pass("a question keeps the text it asks about in sight")

s = show({ text("NARRATION ONE"), tool("a"), text("WHY I NEED IT"), tool("b"), ask(true, false) })
T.assert(s:find("APPROVAL CARD", 1, true) and s:find("WHY I NEED IT", 1, true) and blocks(s) == 1,
  "a waiting approval shows below the folded block:\n" .. s)
T.pass("a waiting approval is outside the folded block")

s = show({ text("NARRATION ONE"), tool("a"), ask(true, true), text("NARRATION TWO"), tool("b"), text("THE ANSWER") })
T.assert(not s:find("Approve", 1, true) and blocks(s) == 1 and s:find("work · 2 steps", 1, true),
  "an answered approval folds into the block and is no step:\n" .. s)
T.pass("an answered approval joins the block")
T.done()

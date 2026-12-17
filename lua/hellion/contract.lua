-- What the viewer needs from a driver (an agent it shows and drives), and the
-- check that a driver accounts for all of it.
--
-- Every feature the viewer has is listed in FEATURES, once. A driver says, for
-- each, whether it does it:
--
--   driver.features(S) -> { [id] = true | "why not" | { partial = "what is missing" }
--                                | { native = "what the agent does instead" } }
--
-- true: supported (for an action, the driver's actions table has it).
-- { partial = … }: works, with a limit on this agent; the key stays live and
-- says the limit. { native = … }: not needed, the agent does it on its own (a
-- key notices so instead of acting). A string: a gap, with the reason, shown
-- wherever the feature would be. A feature the driver says nothing about is a
-- conformance error, reported at start-up: a new feature, or a new driver,
-- cannot leave one silently undone. Every difference between agents is said:
-- none is left for you to find by testing.
--
-- features() is asked each time (a driver may learn what it can do only after
-- connecting: an ACP agent's extensions), so keys always do or say something.
--
-- Actions (a key the viewer maps) are called as driver actions:
--   S.driver_actions[id]()   (the table the driver fills in attach)
local M = {}

-- kind: "action" (a key; the driver implements it), "behaviour" (the driver
-- does it as part of the conversation; no key of its own)
M.FEATURES = {
  -- keys ---------------------------------------------------------------------
  { id = "interrupt", kind = "action", key = "<leader>ai", desc = "Interrupt the agent" },
  { id = "background", kind = "action", key = "<leader>ab", desc = "Send running tool calls to the background (Ctrl+B)" },
  { id = "dialog", kind = "action", key = "<leader>ad", desc = "The agent's dialogs and settings" },
  { id = "voice", kind = "action", key = "<leader>av", desc = "Voice: dictate into the prompt" },
  { id = "model", kind = "action", key = "<leader>am", desc = "Pick the model" },
  { id = "mode", kind = "action", key = "<leader>aM", desc = "Pick the permission mode" },
  { id = "sessions", kind = "action", key = "<leader>al", desc = "List / switch sessions" },
  { id = "rewind", kind = "action", key = "x", desc = "Rewind to before the message under the cursor (x again: cancel)" },
  -- what a conversation does ----------------------------------------------------
  { id = "send", kind = "behaviour", desc = "Send a message (typed text, images)" },
  { id = "steer", kind = "behaviour", desc = "A message sent while the agent works joins the running turn" },
  { id = "pastes", kind = "behaviour", desc = "Pasted text reaches the agent marked as pasted" },
  { id = "file_mentions", kind = "behaviour", desc = "@file in a message attaches the file" },
  { id = "shell_mode", kind = "behaviour", desc = "!command runs a shell command into the conversation" },
  { id = "commands", kind = "behaviour", desc = "/ lists the agent's commands, with what each does" },
  { id = "questions", kind = "behaviour", desc = "The agent's questions answered in the transcript" },
  { id = "permissions", kind = "behaviour", desc = "Permission prompts answered in the transcript" },
  { id = "live_text", kind = "behaviour", desc = "Text shown while it is being written" },
  { id = "tasks", kind = "behaviour", desc = "The tasks list: subagents and background shells" },
  { id = "stop_task", kind = "behaviour", desc = "x in the tasks list stops a shell" },
  { id = "stop_agents", kind = "behaviour", desc = "X in the tasks list stops every subagent" },
  { id = "compaction", kind = "behaviour", desc = "Compactions shown where they happened, with their summary" },
  { id = "usage", kind = "behaviour", desc = "Plan usage and limits" },
  { id = "history", kind = "behaviour", desc = "An earlier session shown whole when opened" },
  { id = "resume", kind = "behaviour", desc = "A hot reload comes back to the same session" },
}
M.BY_ID = {}
for _, f in ipairs(M.FEATURES) do M.BY_ID[f.id] = f end

-- What the driver says about each feature, with the problems in what it says.
function M.report(S)
  local d = S.driver
  local said = d and d.features and d.features(S) or {}
  local acts = S.driver_actions or {}
  local out, problems = {}, {}
  for _, f in ipairs(M.FEATURES) do
    local v = said[f.id]
    local row = { feature = f }
    if v == true or (type(v) == "table" and type(v.partial) == "string") then
      row.ok, row.state = true, v == true and "ok" or "partial"
      if row.state == "partial" then row.why = v.partial end
      if f.kind == "action" and not acts[f.id] then
        row.ok, row.state, row.why = false, "gap", "said supported, but the driver has no action for it"
        problems[#problems + 1] = f.id .. ": " .. row.why
      end
    elseif type(v) == "table" and type(v.native) == "string" then
      row.ok, row.state, row.why = false, "native", v.native
    elseif type(v) == "string" and v ~= "" then
      row.ok, row.state, row.why = false, "gap", v
    else
      row.state = "gap"
      row.ok, row.why = false, "the driver does not say whether it does this"
      problems[#problems + 1] = f.id .. ": " .. row.why
    end
    out[#out + 1] = row
  end
  for id in pairs(said) do
    if not M.BY_ID[id] then problems[#problems + 1] = id .. ": not a feature of the contract" end
  end
  return out, problems
end

-- Supported? Else why not. The third value is the state: "ok", "partial"
-- (supported, the second value says the limit), "native" or "gap".
function M.can(S, id)
  local d = S.driver
  local v = d and d.features and d.features(S)[id]
  if v == true then return true, nil, "ok" end
  if type(v) == "table" and v.partial then return true, v.partial, "partial" end
  if type(v) == "table" and v.native then return false, v.native, "native" end
  return false, type(v) == "string" and v or "not declared by this driver", "gap"
end

local function agent_name(S)
  return S.driver and S.driver.label and S.driver.label(S) or (S.driver and S.driver.name or "this agent")
end

-- The function a key calls: the driver's action, or a notice of the gap.
function M.action(S, id)
  return function(...)
    local ok, why, state = M.can(S, id)
    local fn = (S.driver_actions or {})[id]
    if ok and fn then
      -- the status row says "interrupted" for work the user stopped
      if id == "interrupt" and S.effective and S.effective() ~= "idle" then S.interrupted = {} end
      return fn(...)
    end
    local f = M.BY_ID[id]
    if state == "native" then
      return vim.notify(("%s: not needed with %s (%s)"):format(f and f.desc or id, agent_name(S), why))
    end
    vim.notify(("%s: not available with %s (%s)"):format(f and f.desc or id, agent_name(S),
      ok and "no action" or why), vim.log.levels.WARN)
  end
end

-- The key's description, with the gap when there is one (which-key shows it).
function M.desc(S, id)
  local f = M.BY_ID[id]
  local _, why, state = M.can(S, id)
  if state == "ok" then return f.desc end
  local lead = ({ partial = " — limited: ", native = " — not needed: " })[state] or " — unavailable: "
  return f.desc .. lead .. why
end

-- At start-up: conformance problems are errors, not something to find later.
function M.check(S)
  local _, problems = M.report(S)
  if #problems > 0 then
    vim.notify("Hellion driver '" .. (S.driver and S.driver.name or "?") .. "' does not meet the contract:\n  "
      .. table.concat(problems, "\n  "), vim.log.levels.ERROR)
  end
  return problems
end

M.MARK = { ok = "✓", partial = "◐", native = "·", gap = "✗" }

-- :HellionFeatures — every feature, and what this driver does with it.
function M.show(S)
  local rows = M.report(S)
  local lines = { ("Hellion features with %s"):format(S.driver and S.driver.name or "?"), "" }
  for _, r in ipairs(rows) do
    lines[#lines + 1] = ("%s %-14s %s%s"):format(M.MARK[r.state] or "✗", r.feature.id,
      r.feature.key and (r.feature.key .. "  ") or "", r.why and (r.feature.desc .. " — " .. r.why) or r.feature.desc)
  end
  lines[#lines + 1] = ""
  lines[#lines + 1] = "✓ supported  ◐ works, with the limit said  · not needed: the agent does it itself  ✗ missing"
  vim.notify(table.concat(lines, "\n"))
end

return M

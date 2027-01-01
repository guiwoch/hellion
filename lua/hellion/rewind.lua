-- Going back to before a message: what is offered, and what each choice would do. Plain data in, plain data out.
local M = {}

-- plan: the daemon's answer to "rewind.plan"; items: the conversation's; id: the message's.
-- Returns what one picks from: { { label, act = { talk =, files =, edit = } or nil to leave it }, … }, and notes about it: { { text, warn = true }, … }
function M.choices(plan, items, id)
  local from, turns, calls = nil, 0, 0
  for _, it in ipairs(items) do
    if it.id == id then from = it end
    if from and it.kind == "user" and not it.own then turns = turns + 1 elseif from and it.kind == "tool" then calls = calls + 1 end
  end
  local code = false -- (files only said to be lost don't count)
  for _, f in ipairs(plan.files or {}) do code = code or f["do"] ~= "skip" end
  local out, notes = {}, {}
  local function offer(label, act) out[#out + 1] = { label = label, act = act } end
  local function note(text, warn) notes[#notes + 1] = { text, warn = warn or nil } end

  if plan.how == "none" then
    if code then offer("Restore code and edit message", { files = true, edit = true }) end
    offer("Edit message", { edit = true })
    local why = type(plan.why) == "string" and plan.why or "the agent can't go back to this message"
    note("conversation: kept (" .. why .. "); the message is copied to the message box")
  else
    if code then offer("Restore code and conversation", { talk = true, files = true }) end
    offer("Restore conversation", { talk = true })
    local parts = { turns > 1 and turns .. " turns" or "this turn" }
    if calls > 0 then parts[2] = calls .. (calls == 1 and " tool call" or " tool calls") end
    note(("drops conversation%s (%s)"):format(from and (from.ts or "") ~= "" and " from " .. from.ts or "", table.concat(parts, ", ")), turns > 1)
    if plan.how == "anew" then note("conversation: first message, the agent starts a new session") end
  end
  if code then offer("Restore code", { files = true }) end
  offer("Never mind")

  if #(plan.files or {}) > 0 then
    note("code put back:")
    for _, f in ipairs(plan.files) do
      local what = f["do"]
      note((what == "delete" and "    − " or what == "skip" and "    ✗ " or "    ↺ ") .. f.path .. (what == "delete" and "  (made since, deleted)" or "")
        .. (what == "skip" and "  (cannot be put back: " .. (f.why or "unknown") .. ")" or "") .. (f.yours and "  (later edits by others are lost too)" or ""), f.yours or what == "skip")
    end
  else note("code: no code changed since") end
  if plan.unseen then note("code: changes made before this session was opened here are not known", true) end
  return out, notes
end

-- what was done to files, in words. r: { restored, removed, not }. Returns the words, and whether something failed
function M.done(r)
  local function files(n) return n .. (n == 1 and " file" or " files") end
  local t = {}
  if r.restored > 0 then t[#t + 1] = files(r.restored) .. " restored" end
  if r.removed > 0 then t[#t + 1] = files(r.removed) .. " deleted" end
  local lost = r["not"] or {}
  if #lost > 0 then t[#t + 1] = "not restored: " .. table.concat(lost, ", ") end
  return #t > 0 and table.concat(t, ", ") or nil, #lost > 0
end

return M

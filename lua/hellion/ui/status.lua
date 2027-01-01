-- The row at the end of a conversation: what the agent is doing, or how it ended. Plain data in, plain data out.
-- s: see conversation.lua. s.status: { state = "working" | "compacting" | "starting" | "waiting" | "answering" | "recording" | "done" | "interrupted" | "error",
--   since = when it began, took = how long it took, activity, error, header = of the question being answered, speed = "~40 tok/s" }. s.now: the time.
local look = require("hellion.ui.look")
local M = {}

function M.clock(secs)
  secs = math.max(0, math.floor(secs))
  if secs < 60 then return secs .. "s" end
  if secs < 3600 then return ("%dm %02ds"):format(secs / 60, secs % 60) end
  return ("%dh %02dm"):format(secs / 3600, secs % 3600 / 60)
end

local ENDED = { done = { "✓ ", "HellionToolName" }, interrupted = { "✗ ", "DiagnosticError" } }

-- what the last thing in sight is at, which the row then need not say again: "thought", "tool" or nil
local function busy(items)
  for i = #items, 1, -1 do
    local it = items[i]
    if it.kind ~= "pending" then
      return it.kind == "thought" and it.live and "thought" or it.kind == "tool" and not it.output and "tool" or nil
    end
  end
end
local function asked(items)
  for i = #items, math.max(1, #items - 200), -1 do
    local it = items[i]
    if it.kind == "tool" and it.ask then return not it.output and it.ask or nil end
  end
end
-- the compaction not finished yet, which this row tells about instead of a divider of its own
function M.compacting(s)
  local state, items = (s.status or {}).state, s.items
  if state ~= "compacting" and state ~= "interrupted" then return nil end
  for i = #items, 1, -1 do
    if items[i].kind == "compact" then return not items[i].post and items[i] or nil end
    if items[i].kind == "user" then return nil end
  end
end

local function parts_of(s)
  local x, out = s.status, {}
  local state, items = x.state, s.items
  local function add(text, hl, more) out[#out + 1] = vim.tbl_extend("force", { text, hl }, more or {}) end
  local function time(secs) if secs then add("  " .. M.clock(secs), "HellionDim") end end
  local function going() time(x.since and (s.now or x.since) - x.since) end
  local activity = ""
  if state == "working" and s.thought_bottom ~= false and busy(items) == "thought" then
    add("∴", "HellionToolName", { beat = { "hellion.thought" } })
    add(" ", "HellionToolName") add("Thinking", "HellionToolName") going()
  elseif state == "working" or state == "compacting" or state == "starting" then
    add("⠋", "HellionToolName", { beat = { "hellion.spinner" } })
    add(" ", "HellionToolName") add(state, "HellionDim") going()
    if state == "working" and (not busy(items) or s.thought_bottom == false and busy(items) == "thought") then activity = x.activity or "" end
    local c = state == "compacting" and M.compacting(s)
    if c then
      add("  ·  " .. (c.trigger == "auto" and "auto" or "by you"), "HellionDim")
      if c.pre then add(("  ·  ctx %dk →"):format(math.floor(c.pre / 1000 + 0.5)), "HellionDim") end
    end
  elseif state == "waiting" then
    local ask = asked(items)
    if ask then add("? ", "HellionHeading") add(ask.permission and "approval needed" or "question", "HellionHeading")
    else add("⚠ waiting for you", "DiagnosticWarn") end
    going()
    activity = x.activity or ""
  elseif state == "answering" then
    add("✎ ", "HellionHeading") add("answering" .. ((x.header or "") ~= "" and "  ·  " .. x.header or ""), "HellionDim")
  elseif state == "recording" then
    add("● ", "DiagnosticError") add("recording  ·  <leader>av to stop", "HellionDim")
  elseif state == "error" then
    add("✗ ", "DiagnosticError") add(x.error or "failed", "DiagnosticError", { cut = true }) time(x.took)
  else
    local icon = ENDED[state] or { "· ", "HellionDim" }
    add(icon[1], icon[2]) add(state, "HellionDim") time(x.took)
  end
  if activity ~= "" then add("  ·  " .. activity, "HellionToolHint", { cut = true, least = 13 }) end
  if (x.speed or "") ~= "" then add("  ·  " .. x.speed, "HellionDim") end
  if s.status_fade and out[1] and not out[1].beat then out[1].beat = { "hellion.status_fade", s.status_fade } end
  return out
end

-- the node, or nil when there is nothing to say
function M.describe(s)
  if not (s.status and s.status.state) then return nil end
  local parts = parts_of(s)
  table.insert(parts, 1, { "  ", "HellionDim" })
  return { set = "status", kind = "line", light = true, indent = look.IN, margin = 0, gap = 1, parts = parts }
end

return M

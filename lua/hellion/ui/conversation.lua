-- A session's items -> what is on screen, as nodes for the engine. Plain data in, plain data out:
-- no window, no state of its own.
--
-- describe{ items, open = { [id] = true }, closed = { [turn] = true }, quotes = { [id] = { [n] = true } },
--   picks = { [id] = see ask.lua }, sending = id, status, now = see status.lua, label, model, cwd, working = the agent is at it,
--   view = a task that is looked at instead, see tasks.lua } -> { node, … }, each before what is under it
local look, turns_of = require("hellion.ui.look"), require("hellion.ui.turns")
require("hellion.ui.header")
local ask, status, panel = require("hellion.ui.ask"), require("hellion.ui.status"), require("hellion.ui.panel")
local tasks = require("hellion.ui.tasks")
local M = { PEEK = 3 } -- (how many of the newest calls a folded block shows)
local IN, TEXT, BAND = look.IN, look.TEXT, look.BAND

local clock = status.clock
local function some(n, what) return ("%d %s%s"):format(n, what, n == 1 and "" or "s") end
local function thousands(n) return n and ("%dk"):format(math.floor(n / 1000 + 0.5)) or "?" end

-- what each kind of item is -------------------------------------------------------
-- (add: adds a node under what is being described)

local item = {}

local function images(it, s) return it.images and some(#it.images, "image") .. " · <leader>ap · " .. s or s end

function item.user(it, add, s)
  local choices, label, keys = panel.inside(s, it.id)
  add(it.id, { kind = "hellion.message", turn = "roll", stop = it.kind ~= "pending" and "message" or nil, indent = IN, text = it.text, bar = "HellionUserBar", base = "HellionUser", quotes = s.quotes and s.quotes[it.id],
    choices = choices, keys = keys, right = (label or "") .. (s.closed[it.id] and "folded · " or "") .. images(it, it.ts .. " ") })
end
function item.queued(it, add, s)
  add(it.id, { kind = "hellion.message", turn = "roll", stop = it.kind ~= "pending" and "message" or nil, indent = IN, text = it.text, bar = "HellionUserBar", base = "HellionUser", quotes = s.quotes and s.quotes[it.id],
    right = images(it, (s.closed[it.id] and "folded · " or "") .. "sent while working · " .. it.ts .. " ") })
end
function item.pending(it, add)
  add(it.id, { kind = "hellion.message", turn = "roll", stop = it.kind ~= "pending" and "message" or nil, indent = IN, text = it.text, bar = "HellionQueuedBar", base = "HellionQueued", right = images(it, "queued ") })
end

function item.text(it, add)
  add(it.id, { kind = "markdown", style = "hellion", indent = IN, margin = TEXT, text = it.text, base = it.summary and "HellionNote" or nil, live = it.live or false,
    pace = "hellion.words", motion = it.summary and "hellion.note" or "hellion.text" })
end

local function first_line(text)
  for l in (text or ""):gmatch("[^\n]+") do
    l = vim.trim((vim.trim(l):gsub("^#+%s*", ""):gsub("^[-*>]+%s*", ""):gsub("%*%*", ""):gsub("`", "")))
    if l ~= "" then return l end
  end
  return ""
end
function item.thought(it, add, s)
  local open = s.open[it.id] or (s.thought_live and it.live and s.working) or false
  local glyph = open and "∵" or "∴"
  local parts = {
    { glyph, "HellionThoughtHead", beat = it.live and s.working and { "hellion.thought" } or nil },
    { " " .. (it.live and "Thinking" or "Thought"), "HellionThoughtHead" },
  }
  if not open then parts[#parts + 1], parts[#parts + 2] = { "  ", "HellionDim" }, { first_line(it.text), "HellionNote", cut = true, least = 12 } end
  add(it.id, { kind = "line", indent = IN, margin = BAND, parts = parts, open = open, guide = look.THOUGHT, turn = "turn" })
  add(it.id .. "/text", { kind = "markdown", style = "hellion", under = it.id, indent = 2, margin = look.DEEP, text = it.text, base = "HellionThought", live = it.live or false,
    pace = "hellion.words", motion = "hellion.thought" })
end

function item.compact(it, add, s)
  local stats = { it.trigger == "auto" and "auto" or "by you" }
  if it.pre or it.post then stats[2] = ("ctx %s → %s tok"):format(thousands(it.pre), thousands(it.post)) end
  if it.ms and it.ms > 1000 then stats[#stats + 1] = clock(it.ms / 1000) end
  add(it.id, { kind = "line", indent = IN, margin = BAND, open = s.open[it.id] or false,
    parts = { { "── ", "HellionDim" }, { "Compacted", "HellionHeading" }, { "  " .. table.concat(stats, " · ") .. " ", "HellionDim" }, { "─", "HellionDim", fill = true } } })
  if (it.summary or "") ~= "" then
    add(it.id .. "/text", { kind = "markdown", style = "hellion", under = it.id, margin = TEXT, text = it.summary, base = "HellionNote" })
  end
end

function item.task(it, add)
  local what, desc, rest = "Task", it.summary or "", ""
  local agent = desc:match('^Agent "(.*)" %w+$')
  local cmd, how = desc:match('^Background command "(.*)" (.*)$')
  if agent then what, desc = "Agent", agent
  elseif cmd then what, desc, rest = "Shell", cmd, how:gsub("^completed ", ""):gsub("[()]", "") end
  local stats = {}
  if it.tools then stats[#stats + 1] = some(it.tools, "tool") end
  if it.tokens then stats[#stats + 1] = thousands(it.tokens) end
  if it.ms then stats[#stats + 1] = clock(it.ms / 1000) end
  if rest ~= "" then stats[#stats + 1] = rest end
  local ok = it.status == "completed"
  add(it.id, { kind = "line", call = true, indent = IN, margin = BAND, parts = { { ok and "✓ " or "✗ ", ok and "HellionToolDone" or "HellionToolError" }, { what, "HellionToolName" },
    { "  ", "HellionDim" }, { desc, "HellionToolHint", cut = true },
    { (#stats > 0 and "  " .. table.concat(stats, " · ") or "") .. ((it.agent or it.shell) and "  ⏎" or ""), "HellionDim" } } })
end

function item.tool(it, add, s)
  if it.ask then return ask.describe(it, add, s) end
  local out = it.output
  local pulsing = not out and (s.working or it.agent or it.shell)
  local parts = { { "⏺", not out and "HellionToolRunning" or out.error and "HellionToolError" or "HellionToolDone", beat = pulsing and { "hellion.tool" } or nil }, { " " .. it.name, "HellionToolName" } }
  local function put(text, hl, more) parts[#parts + 1] = vim.tbl_extend("force", { text, hl }, more or {}) end
  if it.via then put(" via " .. it.via, "HellionDim") end
  if it.progs and #it.progs > 0 then
    put(" · ", "HellionDim")
    put(table.concat(vim.list_slice(it.progs, 1, 4), ", ") .. (#it.progs > 4 and ", …" or ""), "HellionCode")
  end
  if (it.hint or "") ~= "" then put("  ", "HellionDim") put(it.hint, "HellionToolHint", { cut = true }) end
  if it.diff then
    put(("  +%d"):format(it.add or 0), "HellionDiffAddCount")
    put((" -%d"):format(it.rm or 0), "HellionDiffDelCount")
  end
  add(it.id, { kind = "line", indent = IN, margin = BAND, parts = parts, open = s.open[it.id] or false, guide = look.BODY, call = true, stop = "call", running = not out or nil })
  local function under(name, x) x.under, x.indent = it.id, 4 add(it.id .. "/" .. name, x) end
  if it.diff then
    if it.via_overlap then under("note", { kind = "line", text = "another command ran at the same time; some of this may be its", hl = "HellionDim" }) end
    under("diff", { kind = "hellion.diff", files = it.diff, names = it.name ~= "Edit" and it.name ~= "Write" or #it.diff > 1 })
    return
  end
  local has_in = it.input and (it.input.body or "") ~= ""
  if has_in then under("in", { kind = "hellion.code", text = it.input.body, lang = it.input.lang, most = s.most }) end
  if out and (out.body or "") ~= "" then
    under("out", { kind = "hellion.code", text = out.body, lang = out.lang, most = s.most, gap = it.input and 1 or 0,
      hl = out.error and "HellionOutputError" or out.lang == "" and "HellionOutput" or nil })
  end
end

-- a turn's work block ------------------------------------------------------------------

local function work_head(items, open, working)
  local calls, thoughts, failed, running, names, order = 0, 0, 0, nil, {}, {}
  for _, it in ipairs(items) do
    if it.kind == "tool" and not it.ask then
      calls = calls + 1
      if not names[it.name] then order[#order + 1] = it.name end
      names[it.name] = (names[it.name] or 0) + 1
      if it.output and it.output.error then failed = failed + 1 end
      if not it.output then running = it.name end
    elseif it.kind == "thought" then thoughts = thoughts + 1 end
  end
  local nth = {} -- (the most used first; equals as they came)
  for i, n in ipairs(order) do nth[n] = i end
  table.sort(order, function(a, b) if names[a] ~= names[b] then return names[a] > names[b] end return nth[a] < nth[b] end)
  local parts = { { open and "▾ " or "▸ ", "HellionDim" }, { "work · " .. some(calls, "step") .. (thoughts > 0 and " · " .. some(thoughts, "thought") or ""), "HellionWork" } }
  if failed > 0 then parts[#parts + 1] = { (" · %d failed"):format(failed), "HellionToolError" } end
  if running and open then
    parts[#parts + 1] = { " · running " .. running, "HellionToolName" }
    if working then parts[#parts + 1] = { " ", "HellionDim" } parts[#parts + 1] = { "⏺", "HellionToolRunning", beat = { "hellion.tool" } } end
  end
  local list = "  "
  for _, n in ipairs(order) do list = list .. ("  %s %d"):format(n, names[n]) end
  parts[#parts + 1] = { list, "HellionDim", cut = true }
  return parts
end

-- Folded, a block shows the step it is at: what was last said and the newest calls it led to; nothing once
-- the answer is there. Everything else stays described, just hidden. Returns which, how many calls came before, and its name.
local function shown(block, answer)
  local at
  for i, it in ipairs(block) do if it.kind == "text" then at = i end end
  local show, calls = {}, {}
  if answer then return show, 0, answer.id end
  if at then show[block[at]] = true end
  for i = (at or 0) + 1, #block do
    local it = block[i]
    if it.kind == "tool" and not it.ask or it.kind == "task" then calls[#calls + 1] = it
    elseif it.kind == "thought" and it.live then show[it] = true end
  end
  for i = math.max(1, #calls - M.PEEK + 1), #calls do show[calls[i]] = true end
  return show, math.max(0, #calls - M.PEEK), at and block[at].id or "start"
end

-- is there an empty row between two things? --------------------------------------------------

local function spacing()
  local last, inside
  return function(kind, in_block)
    local tight = kind == "tool" or in_block and (kind == "thought" or kind == "work" or kind == "text" and last == "work")
    local none = last == nil or tight and (last == "tool" or last == "work" or inside and last ~= "task")
    last, inside = kind, in_block
    return none and 0 or 1
  end
end

function M.describe(s)
  s = vim.tbl_extend("keep", s, { open = {}, closed = {}, most = 60 })
  local out, gap = {}, spacing()
  local function put(id, x) x.set = id out[#out + 1] = x end
  local function one(it, block, hidden)
    local first = true
    item[it.kind](it, function(id, x)
      if first then
        first = false
        if block then x.under, x.indent = block, (x.indent or 0) end
        if hidden then x.hidden = true else x.hidden, x.gap = false, gap(it.kind, block ~= nil) end
      end
      put(id, x)
    end, s)
  end
  if s.view then tasks.head(s, put) -- (a task's own: nothing under it but what it did)
  else put("header", { kind = "hellion.header", indent = IN, label = s.label, model = s.model, cwd = s.cwd }) end
  gap("header")
  local unfinished = status.compacting(s)
  for _, t in ipairs(turns_of(s.items)) do
    if t.first and t.first ~= unfinished then one(t.first) end
    if not (t.first and s.closed[t.id]) then
      local held -- a text being written below a folded block: only whole does it show whether it is the answer or leads to more calls
      for i, seg in ipairs(t.segs) do
        if seg.item then one(seg.item, nil, seg.item == held)
        else
          local open, nxt = s.open[seg.id] or false, t.segs[i + 1]
          nxt = nxt and nxt.item and nxt.item.kind == "text" and nxt.item or nil
          if nxt and nxt.live and not open then held = nxt end
          local show, before, step = shown(seg.work, nxt and not nxt.live and nxt or nil)
          put(seg.id, { kind = "line", indent = IN, margin = BAND, band = { "HellionWorkBand", #"▸ " }, parts = work_head(seg.work, open, s.working), gap = gap("work"), guide = look.STEP,
            step = not open and step or nil })
          local noted = open or before == 0
          for _, it in ipairs(seg.work) do
            if not noted and show[it] and it.kind ~= "text" then
              noted = true
              put(seg.id .. "/more", { kind = "line", under = seg.id, indent = IN, text = ("… %d earlier"):format(before), hl = "HellionDim", gap = gap("work", true) })
            end
            one(it, seg.id, not open and not show[it])
          end
        end
      end
    end
  end
  for _, it in ipairs(s.items) do if it.kind == "pending" then one(it) end end
  if s.view then return out end
  out[#out + 1] = panel.describe(s)
  out[#out + 1] = status.describe(s)
  return out
end

return M

-- What the daemon knows -> what is shown: things in, items out (see ui/conversation.lua), and what goes round them.
-- All meaning is given here: what a tool is called, what its hint is, which questions go with which call.
local status = require("hellion.ui.status")
local R = {}
R.__index = R

local TOOL_NAMES = {
  run_command = "Bash", bash = "Bash", terminal = "Bash",
  read_file = "Read", view_file = "Read",
  edit_file = "Edit", replace_file_content = "Edit", multi_replace_file_content = "Edit",
  write_file = "Write", write_to_file = "Write",
  search_web = "WebSearch",
  invoke_subagent = "Agent",
}
local KINDS = { execute = "Bash", read = "Read", edit = "Edit", delete = "Delete", move = "Move", search = "Grep", fetch = "WebFetch", think = "Think" }

-- the programs a shell command runs, for its row
local SH_SKIP = {
  cd = 1, echo = 1, printf = 1, export = 1, set = 1, ["true"] = 1, ["false"] = 1,
  [":"] = 1, ["local"] = 1, ["for"] = 1, done = 1, fi = 1, esac = 1, case = 1,
  ["in"] = 1, ["else"] = 1, ["return"] = 1, exit = 1, test = 1, ["["] = 1,
  ["[["] = 1, ["{"] = 1, ["}"] = 1, wait = 1, read = 1, shift = 1, unset = 1,
  source = 1, ["."] = 1, eval = 1, exec = 1, trap = 1, ["break"] = 1, continue = 1,
}
local SH_LEAD = {
  ["do"] = 1, ["then"] = 1, elif = 1, ["if"] = 1, ["while"] = 1, ["until"] = 1,
  ["!"] = 1, sudo = 1, time = 1, nohup = 1, env = 1, command = 1, builtin = 1,
  xargs = 1, timeout = 1, nice = 1, stdbuf = 1,
}

local function shell_programs(cmd)
  if type(cmd) ~= "string" or cmd == "" then return nil end
  local text = cmd:gsub("'[^']*'", "''"):gsub('"(.-)"', "''")
  local out, seen = {}, {}
  for seg in text:gmatch("[^;&|\n(`)]+") do
    local words = {}
    for w in seg:gmatch("%S+") do words[#words + 1] = w end
    local i = 1
    while words[i] and (SH_LEAD[words[i]] or words[i]:match("^%w+=") or words[i]:match("^%-") or words[i]:match("^%d+$")) do
      i = i + 1
    end
    local w = words[i] and vim.fs.basename(words[i])
    if w and w ~= "" and not SH_SKIP[w] and w:match("^[%w%.%+%-%_]+$") and not w:match("^%-") and not seen[w] then
      seen[w] = true
      out[#out + 1] = w
    end
  end
  return #out > 0 and out or nil
end

-- line: where in the file the texts begin (1)
local function unified_diff(path, old_text, new_text, line)
  local ok, raw = pcall(vim.text.diff, old_text or "", new_text or "", { result_type = "unified", ctxlen = 2 })
  if not ok or type(raw) ~= "string" or raw == "" then return nil, 0, 0 end
  local hunks, cur, old_s, new_s = {}, nil, 1, 1
  local add_n, rm_n = 0, 0
  for _, l in ipairs(vim.split(raw, "\n", { plain = true })) do
    local os_s, ns_s = l:match("^@@ %-(%d+),?%d* %+(%d+),?%d* @@")
    if os_s then
      if cur and #cur > 0 then hunks[#hunks + 1] = { old = old_s, new = new_s, lines = cur } end
      old_s, new_s, cur = tonumber(os_s) + (line or 1) - 1, tonumber(ns_s) + (line or 1) - 1, {}
    elseif cur and l ~= "" and not l:match("^\\ No newline") then
      cur[#cur + 1] = l
      if l:sub(1, 1) == "+" then add_n = add_n + 1
      elseif l:sub(1, 1) == "-" then rm_n = rm_n + 1 end
    end
  end
  if cur and #cur > 0 then hunks[#hunks + 1] = { old = old_s, new = new_s, lines = cur } end
  if #hunks == 0 then return nil, 0, 0 end
  return { { file = path or "", hunks = hunks } }, add_n, rm_n
end

local function one_line(s) return (tostring(s):gsub("%s+", " ")) end
local function at(t) return t and os.date("%H:%M", math.floor(t / 1000)) or "" end
local function lang_of(path) return path and path ~= "" and vim.filetype.match({ filename = path }) or "" end

-- a tool call --------------------------------------------------------------------

local function diffs_of(t)
  local out, add, rm = {}, 0, 0
  local function put(path, old, new, line)
    local d, a, r = unified_diff(path, old, new, line)
    if d then out[#out + 1] = d[1] add, rm = add + a, rm + r end
  end
  for _, d in ipairs(t.changed or t.diffs or {}) do put(d.path, d.old, d.new, d.line) end
  local i = type(t.input) == "table" and t.input or {}
  if #out > 0 then return out, add, rm end
  if i.Target and i.Replacement then put(i.Path, i.Target, i.Replacement)
  elseif type(i.Edits) == "table" then for _, e in ipairs(i.Edits) do if type(e) == "table" and e.Target and e.Replacement then put(i.Path, e.Target, e.Replacement) end end
  elseif i.old_string and i.new_string then put(i.file_path, i.old_string, i.new_string) end
  return #out > 0 and out or nil, add, rm
end

local function asked_in(t) -- questions as a call's input has them: of old sessions, where nobody was asked through us
  local qs = {}
  for i, q in ipairs(t.input.questions) do
    local options, name = {}, vim.pesc(q.question or "")
    for k, o in ipairs(q.options or {}) do options[k] = { label = o.label or "", description = o.description or "" } end
    qs[i] = { header = q.header or "", question = q.question or "", multi = q.multiSelect == true, options = options,
      answer = (t.output or ""):match('"' .. name .. '"="(.-)"'), note = (t.output or ""):match('"' .. name .. '"="[^"]*" notes: (.-)%.%s') }
  end
  return { questions = qs }
end

local item = {}
function item.tool(t, things)
  local i = type(t.input) == "table" and t.input or {}
  local named = t.name ~= nil
  local name = t.name or TOOL_NAMES[(t.title or ""):lower()] or KINDS[t.what] or t.title or "Tool"
  local hint = i.description or i.file_path or i.query or i.pattern or i.skill or i.command or i.prompt or i.toolSummary or i.Path or i.CommandLine or ""
  if hint == "" and t.title and t.title ~= name then hint = t.title end
  local x = { kind = "tool", name = name, hint = one_line(hint) }
  local cmd, lang = i.command or i.CommandLine, lang_of(i.file_path or i.Path)
  if type(cmd) == "table" then cmd = table.concat(vim.tbl_map(tostring, cmd), " ") end
  if cmd and (name == "Bash" or not named) then x.input, x.progs = { lang = "bash", body = tostring(cmd) }, shell_programs(tostring(cmd))
  elseif name == "Write" and (i.content or i.Content) then x.input = { lang = lang, body = tostring(i.content or i.Content) }
  elseif name ~= "Read" then
    local rest = {}
    for k, v in pairs(i) do if k ~= "description" then rest[k] = v end end
    if next(rest) then x.input = { lang = "json", body = vim.json.encode(rest, { indent = "  ", sort_keys = true }) } end
  end
  x.diff, x.add, x.rm = diffs_of(t)
  if not x.diff then x.add, x.rm = nil, nil end
  if x.diff and t.changed then -- (a command that edited files is an edit)
    local names = vim.tbl_map(function(d) return vim.fs.basename(d.file) end, x.diff)
    x.via, x.via_overlap, x.name = x.name, t.overlap, "Edit"
    x.hint = table.concat(names, ", ") .. (x.hint ~= "" and " · " .. x.hint or "")
  end
  if t.state ~= "running" then
    local body = t.output or ""
    x.output = { lang = name == "Read" and lang or "", body = body:match("^```[%w_-]*\n(.*)\n```%s*$") or body, error = t.state == "failed" or nil }
  end
  local task = t.runs and things:get(t.runs)
  if task then x[task.kind == "agent" and "agent" or "shell"] = t.runs end
  if name == "AskUserQuestion" and type(i.questions) == "table" then x.ask = asked_in(t) end
  return x
end

local function text_of(t)
  local out, pasted, images = {}, 0, {}
  for _, p in ipairs(t.parts or {}) do
    if p.image then
      images[#images + 1] = p.image
      out[#out + 1] = ("[Image #%d]"):format(#images)
    elseif p.paste and p.paste:find("%S") then
      pasted = pasted + 1
      out[#out + 1] = ('\n<pasted_content id="%d">\n%s\n</pasted_content id="%d">\n'):format(pasted, vim.trim(p.paste), pasted)
    else out[#out + 1] = p.text or p.paste end
  end
  return vim.trim(table.concat(out)), #images > 0 and images or nil
end
function item.message(t)
  local text, images = text_of(t)
  return { kind = t.state == "queued" and "pending" or t.joined and "queued" or "user", text = text, images = images, own = t.own }
end
function item.text(t) return { kind = "text", text = t.text, live = t.live } end
function item.thought(t) return { kind = "thought", text = t.text, live = t.live } end
function item.compaction(t) return { kind = "compact", trigger = t.trigger, pre = t.before, post = t.after, ms = t.took, summary = t.text or "" } end
function item.notice(t, things)
  local task = things:get(t.runs or "") or {}
  return { kind = "task", status = task.state == "done" and "completed" or task.state, shell = t.runs, inline = t.joined or false,
    summary = t.text or ('Background command "%s" %s'):format(task.title or "", task.state or "ended") }
end

-- a question, as ui/ask.lua wants it
local function ask_of(q)
  local qs = {}
  for i, x in ipairs(q.questions) do
    local options, said, a = {}, {}, q.answers and q.answers[i]
    for k, c in ipairs(x.choices or {}) do options[k] = { label = c.name or "", description = c.about or "" } end
    for _, n in ipairs(a and a.chosen or {}) do said[#said + 1] = options[n + 1] and options[n + 1].label end
    if a and (a.own or "") ~= "" then said[#said + 1] = a.own end
    qs[i] = { header = x.header or "", question = x.question or "", multi = x.many or false, options = options,
      answer = q.state == "dismissed" and "cancelled" or a and table.concat(said, ", ") or nil }
  end
  return { permission = q.permission, no_other = q.permission or nil, title = q.title, questions = qs }
end

-- all of it --------------------------------------------------------------------------------

function R.new(things) return setmetatable({ things = things, known = {} }, R) end

-- The items now. Only what changed since is read again. task: of that task, not of the conversation.
function R:items(task)
  local T = self.things
  local asks, out = {}, {}
  for q in T:each("question") do
    local e = not q.permission and q.entry and T:get(q.entry)
    if e and e.task == task then asks[e.id] = q self.known[e.id] = nil end
  end
  for id in pairs(T.changed) do self.known[id] = nil end
  T.changed = {}
  for id in pairs(self.known) do if not T.by[id] then self.known[id] = nil end end
  for _, id in ipairs(T.order) do
    local t = T.by[id]
    if t.thing == "entry" and t.task == task or t.thing == "question" and not task and not (asks[t.entry or ""] == t) then
      local x = self.known[id]
      if not x then
        if t.thing == "question" then
          x = { kind = "tool", name = t.permission and "Approve" or "AskUserQuestion", hint = t.title or "", ask = ask_of(t), question = id, output = t.state ~= "waiting" and { body = "", lang = "" } or nil }
        else
          local fn = item[t.kind]
          if fn then
            x = fn(t, T)
            local q = asks[id]
            if q then
              x.name, x.ask, x.question = "AskUserQuestion", ask_of(q), q.id
              x.output = q.state ~= "waiting" and { body = "", lang = "" } or nil
            end
          end
        end
        if x then
          x.id, x.ts = id, at(t.at)
          if t.runs == nil and t.kind ~= "notice" then self.known[id] = x end -- (what shows a task changes with it)
        end
      end
      if x then out[#out + 1] = x end
    end
  end
  if task and #out == 0 then -- (nothing of its own came: what it was asked)
    for _, t in ipairs(self:tasks()) do if t.id == task and t.prompt then out[1] = { kind = "user", id = task .. ":prompt", ts = "", text = t.prompt, own = true } end end
  end
  return out
end

-- What runs beside the conversation, as ui/tasks.lua wants it
function R:tasks()
  local T, calls, out = self.things, {}, {}
  for e in T:each("entry") do if e.runs and e.kind == "tool" then calls[e.runs] = e end end
  for t in T:each("task") do
    if t.kind ~= "turn" then
      local i = calls[t.id] and type(calls[t.id].input) == "table" and calls[t.id].input or {}
      local command = i.command or i.CommandLine
      if type(command) == "table" then command = table.concat(vim.tbl_map(tostring, command), " ") end
      out[#out + 1] = { id = t.id, kind = t.kind == "agent" and "agent" or "shell", title = one_line(t.title or i.description or command or t.id), state = t.state, done = t.state ~= "running", bad = t.state == "failed" or t.state == "stopped" and t.kind ~= "agent",
        start = t.started and math.floor(t.started / 1000), ended = t.ended and math.floor(t.ended / 1000), tools = t.tools, tokens = t.tokens, now = t.now and one_line(t.now), last = t["end"] or t.state, file = t.file,
        type = i.subagent_type, model = i.model, command = command and tostring(command), prompt = i.prompt }
    end
  end
  return out
end

-- picks (see ui/ask.lua) as the daemon takes answers
function R.answers(it, picks)
  local out = {}
  for i, q in ipairs(it.ask.questions) do
    local p, chosen = picks[i] or { set = {} }, {}
    for k = 1, #q.options do if p.set[k] then chosen[#chosen + 1] = k - 1 end end
    out[i] = { chosen = chosen, own = p.other }
  end
  return out
end
-- what the box gives (see ui/box.lua) as the daemon takes a message
function R.parts(message)
  local out = {}
  for _, p in ipairs(message.parts) do
    local pos, name = 1, p[2] and "paste" or "text"
    while true do
      local a, b, n = p[1]:find("%[Image #(%d+)%]", pos)
      local file = a and message.images[tonumber(n)]
      local upto = a and not file and b or a and a - 1 or #p[1]
      if upto >= pos then out[#out + 1] = { [name] = p[1]:sub(pos, upto) } end
      if file then out[#out + 1] = { image = file } end
      if not a then break end
      pos = b + 1
    end
  end
  return out
end

-- a kept draft as the box takes it: one of its own, or the parts of a message that came back
function R.draft(d)
  if not d.parts then return d end
  local text, images, pastes = "", {}, {}
  local function at() local row, last = select(2, text:gsub("\n", "")), text:match("[^\n]*$") return row, #last end
  for _, p in ipairs(d.parts) do
    if p.image then images[#images + 1] = p.image text = text .. ("[Image #%d]"):format(#images)
    elseif p.paste then
      local r, c = at()
      text = text .. p.paste
      pastes[#pastes + 1] = { r, c, at() }
    else text = text .. (p.text or "") end
  end
  local row, col = at()
  return { lines = vim.split(text, "\n"), images = images, pastes = pastes, cursor = { row + 1, col } }
end

local function option(s, what)
  for _, o in ipairs(s.options or {}) do
    if o.what == what or o.id == what then
      for _, c in ipairs(o.choices or {}) do if c.value == o.value then return c.name or c.value, o end end
      return o.value, o
    end
  end
end
R.option = option
function R:model()
  local s = self.things:get("session") or {}
  local name = option(s, "model")
  if not name then return nil end
  local eff = option(s, "thought_level") or option(s, "effort")
  return { name = tostring(name), effort = eff ~= nil and tostring(eff) or nil, fast = select(2, option(s, "fast")) and select(2, option(s, "fast")).value == true }
end

-- what it is at, as ui/status.lua wants it. speed: see speed.lua
function R:status(items, speed)
  local s = self.things:get("session") or {}
  local took, since = s.took and s.took / 1000, s.since and math.floor(s.since / 1000)
  if s.state == "working" or s.state == "waiting" then
    local doing, compacting = "thinking", false
    for i = #items, math.max(1, #items - 30), -1 do
      local it = items[i]
      if it.kind == "compact" then local t = self.things:get(it.id) compacting = t and t.state == "running" break end
      if it.kind == "tool" and not it.output and not it.ask then doing = it.name .. (it.hint ~= "" and " · " .. it.hint or "") break end
      if it.kind == "user" then break end
    end
    if s.state == "waiting" then
      local q = nil
      for x in self.things:each("question") do if x.state == "waiting" then q = x end end
      doing = q and q.permission and "approve " .. (q.title or "") or "question"
    end
    return { state = compacting and "compacting" or s.state, since = since, activity = doing, speed = speed }
  end
  if s.state == "starting" then return { state = "starting" } end
  if s.error then return { state = "error", error = s.error, took = took } end
  if s.state == "idle" and s.ended then return { state = s.ended == "failed" and "error" or s.ended, took = took, speed = speed } end
  return false
end

-- a moment as agents write it, in seconds; nil when it is none
local function iso(s)
  local y, mo, d, h, mi, sec, rest = tostring(s):match("(%d+)-(%d+)-(%d+)T(%d+):(%d+):(%d+)(.*)")
  if not y then return nil end
  y, mo, d, h, mi, sec = tonumber(y), tonumber(mo), tonumber(d), tonumber(h), tonumber(mi), tonumber(sec)
  if mo <= 2 then y = y - 1 end
  local era = math.floor(y / 400)
  local yoe = y - era * 400
  local doy = math.floor((153 * (mo + (mo > 2 and -3 or 9)) + 2) / 5) + d - 1
  local doe = yoe * 365 + math.floor(yoe / 4) - math.floor(yoe / 100) + doy
  local days = era * 146097 + doe - 719468
  local epoch = days * 86400 + h * 3600 + mi * 60 + sec
  local sign, oh, om = (rest or ""):match("([+-])(%d%d):?(%d%d)")
  if sign then
    local off = tonumber(oh) * 3600 + tonumber(om) * 60
    epoch = epoch + (sign == "+" and -off or off)
  end
  return epoch
end
R.iso = iso
-- the facts round it, as ui/bar.lua wants them
function R:facts()
  local s, m = self.things:get("session") or {}, self:model() or {}
  local f = { name = s.title, folder = s.folder, model = m.name, effort = m.effort, fast = m.fast, limits = {}, agents = 0, shells = 0 }
  if s.context and s.context.used and (s.context.size or 0) > 0 then f.context = math.floor(s.context.used / s.context.size * 100 + 0.5) end
  for _, p in ipairs(s.limits or {}) do
    for _, x in ipairs(p.poolId == "plan" and p.meters or {}) do
      local short = ({ five_hour = "5h", seven_day = "7d" })[x.meterId]
      if short and x.usedPercent then f.limits[#f.limits + 1] = { short, math.floor(x.usedPercent + 0.5), iso(x.resetsAt) } end
    end
  end
  for t in self.things:each("task") do
    if t.state == "running" and t.kind ~= "turn" then local k = t.kind == "agent" and "agents" or "shells" f[k] = f[k] + 1 end
  end
  return f
end

return R

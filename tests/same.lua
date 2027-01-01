-- The same conversation drawn by today's renderer and by the engine: every cell compared.
-- tests/same.sh [case:columns]
-- Where the engine differs on purpose, today's is put right here before comparing:
--   bands inside a work block end where all others do (today's stop 2 cells sooner)
--   of two colours on the same code the later wins, as in any window (today's are in no set order)
--   a long hint after a list of programs isn't cut a cell early ("·" counted in bytes): not tried here
--   code with tabs or control characters is wrapped by its width, not its bytes, so it never passes the edge: transcript.lua has none
--   a work line too long for its row is cut with "…" (today's runs on into the next): transcript.lua has short names
--   a long line in an answer's block of code goes on inside its band (today's spills out of it): transcript.lua clips them
--   a changed line that just fills its row has no band beyond the edge (today's adds one cell)
--   the row of what the agent does is cut when too narrow (today's runs out of the window): not tried here
--   tools used equally often are listed as they came (today's in no set order)
--   the same in a shell's command and output: short here
local root = vim.fn.getcwd()
vim.opt.rtp:prepend(root)
package.path = (vim.env.HELLION_ENGINE or vim.uv.os_homedir() .. "/src/engine") .. "/lua/?.lua;" .. (vim.env.HELLION_ENGINE or vim.uv.os_homedir() .. "/src/engine") .. "/lua/?/init.lua;" .. package.path
local api, fn = vim.api, vim.fn
vim.o.termguicolors, vim.o.laststatus = true, 0
require("hellion.markdown").highlights()
local tree, set = require("hellion.tree"), api.nvim_buf_set_extmark
local nest = tree.nest
tree.nest = function(...)
  local rows = nest(...)
  for i, r in ipairs(rows) do if r.band_w then rows[i] = vim.tbl_extend("force", r, { band_w = r.band_w + 2 }) end end
  return rows
end
local sort = table.sort
table.sort = function(t, less) -- (equals stay as they were)
  if not less then return sort(t) end
  for i = 2, #t do
    local x, k = t[i], i - 1
    while k > 0 and less(x, t[k]) do t[k + 1], k = t[k], k - 1 end
    t[k + 1] = x
  end
end
local turn = 0
api.nvim_buf_set_extmark = function(buf, ns, l, c, o)
  if o.priority == 100 and o.hl_group:byte() == 64 then turn = turn + 1 o.priority = 100 + turn % 60000 end
  return set(buf, ns, l, c, o)
end
require("engine").motion.on = false
local render, talk = require("hellion.render"), require("hellion.ui.conversation")

vim.o.swapfile = false
local function item(kind, id, x) x.kind, x.id = kind, id return x end
local LONG = "The adapter is started **once** and then kept, so a session that `ends early` leaves nothing behind while the view reads every row from the cache, *as it should*; see [the notes](http://x.y/z) for the rest of it — naïve “quotes” and 日本語 too."
local ANSWER = LONG .. "\n\n## What changed\n\n- the first thing, which is short\n- the second, " .. LONG .. "\n  - deeper `one`\n1. numbered\n\n```lua\nlocal x = require('a').b -- note\nif x then return \"yes\" end\n```\n\n| File | What | Lines |\n|---|---|---|\n| `a.lua` | " .. LONG .. " | 12 |\n| b.lua | short | 3 |\n\n> quoted **words**\n\n---\n\nThe end."
local DIFF = { { file = "/tmp/x/a.lua", hunks = { { old = 8, new = 8, lines = { " local a = 1", "-local b = 2", "+local b = 3 -- " .. ("long "):rep(40), " return a" } }, { old = 98, new = 98, lines = { "+x = 1" } } } } }
local function tool(id, name, x) return item("tool", id, vim.tbl_extend("force", { name = name, hint = "", output = { body = "", lang = "" } }, x or {})) end
local ITEMS = {
  item("user", "u1", { ts = "20:28", text = "Fix the **thing** in `a.lua`\nand look at " .. LONG }),
  item("thought", "h0", { text = "# Let me see\nwhat this is about, " .. LONG }),
  item("text", "x1", { text = "I'll look at the files first." }),
  tool("a1", "Read", { hint = "lua/hellion/render.lua" }),
  tool("a2", "Bash", { hint = "grep -rn something", progs = { "grep", "sed" }, input = { body = "grep -rn x lua | head\ncat > a.py <<'EOF'\nprint('x')\nEOF", lang = "bash" }, output = { body = "one\ntwo " .. ("wide "):rep(50) .. "\nthree", lang = "" } }),
  item("text", "x2", { text = "Now the edit:\n\n```lua\nreturn 1\n```" }),
  tool("a3", "Edit", { hint = "a.lua" .. (" and"):rep(40), diff = DIFF, add = 2, rm = 1 }),
  item("thought", "h1", { text = "Is that all?\n\nI think **so**." }),
  tool("a4", "Bash", { hint = "make test " .. ("very "):rep(40), via = "codex", output = { body = "error: no", lang = "", error = true }, input = { body = "make test", lang = "bash" } }),
  item("text", "x3", { text = ANSWER }),
  item("task", "k1", { status = "completed", summary = 'Agent "look for the leak" completed', tools = 12, tokens = 45200, ms = 81000, agent = {} }),
  item("compact", "c1", { trigger = "auto", pre = 150000, post = 32000, ms = 12000, summary = "What was **done** so far." }),
  item("user", "u2", { ts = "20:31", text = "> the first line you wrote\n> and more\n\nwhy?\n<pasted_content id=\"3\">\n  some code\n</pasted_content id=\"3\">\nsee [Image #1]", images = { 1 } }),
  item("text", "x4", { text = "Because." }),
  item("queued", "q1", { ts = "20:33", text = "and this?" }),
  tool("b1", "Read", { hint = "one" }), tool("b2", "Read", { hint = "two" }), tool("b3", "Grep", { hint = "three" }), tool("b4", "Read", { hint = "four" }), tool("b5", "Write", { hint = "five", output = false }),
  item("pending", "p1", { text = "later" }),
}
for _, it in ipairs(ITEMS) do if it.output == false then it.output = nil end end

-- what one sees of each cell, screen after screen down to the end
local function grid(win)
  api.nvim__inspect_cell(1, 0, 0) -- (the first look numbers the colours anew: what is on screen must be drawn after it)
  local out, p = {}, api.nvim_win_get_position(win)
  local high, wide, page = api.nvim_win_get_height(win), api.nvim_win_get_width(win), api.nvim_get_hl(0, { name = "Normal" }).bg
  for top = 1, api.nvim_buf_line_count(0), high do
    api.nvim_win_call(win, function() fn.winrestview({ topline = top, lnum = top, col = 0 }) end)
    vim.cmd("redraw!")
    for y = 1, high do
      local row = {}
      for x = 1, wide do
        local a = api.nvim__inspect_cell(1, p[1] + y - 1, p[2] + x - 1)
        local ch, h = a[1], a[2] or {}
        local ink = ch:find("%S") and ("%s,%s,%s,%s"):format(h.foreground, h.bold, h.italic, h.underline) or ""
        row[x] = { ch, ("%s %s"):format(h.background ~= page and h.background or "-", ink) }
      end
      out[#out + 1] = row
    end
  end
  return out, api.nvim_buf_line_count(0)
end
-- each row's own text (what is copied), and where the cursor stands at its start and its end
local function places(win)
  local out = {}
  for l, text in ipairs(api.nvim_buf_get_lines(0, 0, -1, true)) do
    local at = {}
    for i, col in ipairs({ 0, math.max(0, #text - 1) }) do
      api.nvim_win_set_cursor(win, { l, col })
      at[i] = fn.wincol()
    end
    out[l] = ("%d-%d %q"):format(at[1], at[2], text)
  end
  return out
end
local function line(r) local t = {} for i, c in ipairs(r) do t[i] = c[1] end return (table.concat(t):gsub("%s+$", "")) end

local bad = 0
local function compare(name, cols, state)
  assert(vim.o.columns == cols, "the screen is not as wide as asked")
  vim.cmd("silent! only! | enew")
  local win, buf = api.nvim_get_current_win(), api.nvim_get_current_buf()
  for k, v in pairs({ number = false, wrap = true, linebreak = true, list = false, cursorline = false, signcolumn = "no" }) do vim.wo[k] = v end
  local S = { win = win, buf = buf, ns = api.nvim_create_namespace("old"), items = state.items, cache = {}, ASK = { picks = state.picks or {}, epoch = 0, sending = state.sending }, open_tools = {}, work_open = {}, turn_closed = state.closed or {},
    diagram_source = {}, diagram_epoch = 0, open_quotes = {}, quote_epoch = 0, placed = {}, last_rows = {}, marks = {}, key_first = {}, turns = {}, live_key = "", following = true,
    acp_label = "claude", model_label = { name = "Opus", effort = "high" }, cwd = "/tmp/x" }
  for id in pairs(state.open or {}) do S.open_tools[id], S.work_open[id] = true, true end
  for id, q in pairs(state.quotes or {}) do for n in pairs(q) do S.open_quotes["quote:" .. id .. ":" .. n] = true end end
  if state.status then
    local x = state.status
    require("hellion.status").attach(S)
    S.hook = { state = (x.state == "done" or x.state == "error" or x.state == "interrupted") and "idle" or x.state == "answering" and "waiting" or x.state == "compacting" and "working" or x.state,
      activity = x.state == "compacting" and "compacting" or x.activity or "", since = x.since, last_turn = x.took, error = x.error }
    S.recording, S.interrupted = x.state == "recording", x.state == "interrupted" and {} or nil
    if x.state == "answering" then S.ASK.typing = { item = state.items[#state.items], q = 1 } end
    if x.speed then S.speed_text = function() return x.speed end end
  end
  local v = state.view
  if v then
    S.view = { body = v.body, it = { id = v.id, kind = v.kind, description = v.title, type = v.type, model = v.model, tools = v.tools, tokens = v.tokens, start = v.start, done = v.done, ["end"] = v.ended, now = v.now, command = v.command, exit = v.last, status = v.state } }
    S.saved = { items = state.items }
  end
  local p = state.panel
  if p and p.into then
    local files, never = {}, #p.items
    for _, f in ipairs(state.plan.files) do files[#files + 1] = { path = f.path, action = f["do"], why = f.why } end
    for _, it in ipairs(state.items) do if it.id == p.into then S.rewind = { item = it, sel = p.sel, state = never > 0 and "choose" or "finding", options = vim.tbl_map(function(x) return x.label end, p.items), files = files[1] and files, note = not files[1] and "no code changed since" or nil } end end
  elseif p then
    S.panel = { kind = p.usage and "usage" or "pick", title = p.title, subtitle = p.more, sel = p.sel, footer = p.side and ("j/k move · <CR>/1-9 pick · ←/→ %s · Esc close"):format(p.side),
      items = vim.tbl_map(function(x) return { label = x.label, desc = x.desc, current = x.current, pct = x.used } end, p.items) }
    if p.extra then
      local t, h = "", {}
      for _, x in ipairs(p.extra) do h[#h + 1] = { #t, #t + #x[1], x[2] } t = t .. x[1] end
      S.panel.extra = { { text = t, hls = h } }
    end
  end
  local real_time = os.time
  if state.now then os.time = function(t) return t == nil and state.now or real_time(t) end end
  render.redraw(S)
  if state.status then
    api.nvim_buf_set_extmark(buf, S.ns, api.nvim_buf_line_count(buf) - 1, 0, { virt_text = S.row_chunks(S.spinner[1]), virt_text_pos = "eol", hl_mode = "combine" })
  end
  os.time = real_time
  local old, rows = grid(win)
  local old_places = places(win)
  vim.cmd("enew")
  local doc = require("engine").new() doc.manual = true
  doc:view({})
  doc:apply(talk.describe(vim.tbl_extend("force", state, { label = "claude", model = S.model_label, cwd = S.cwd })))
  local t = 0
  repeat t = t + 16 local q, m = doc:frame(t) assert(t < 60000, "it never comes to rest") until not q and not m
  if doc.refused then print(vim.inspect(doc.refused[1])) end
  local new, rows2 = grid(win)
  local new_places = places(win)
  local chars, colours, shown = 0, 0, 0
  for y = 1, math.min(#old, #new) do
    local c, k, at = 0, 0, nil
    for x = 1, #old[y] do
      if old[y][x][1] ~= new[y][x][1] then c = c + 1 elseif old[y][x][2] ~= new[y][x][2] then k = k + 1 at = at or x end
    end
    chars, colours = chars + c, colours + k
    if (c > 0 or k > 0) and shown < (tonumber(vim.env.MOST) or 8) then
      shown = shown + 1
      if c > 0 then print(("  row %d\n    old %s\n    new %s"):format(y, line(old[y]), line(new[y])))
      else print(("  row %d, %d colours from col %d: old %s new %s | %s"):format(y, k, at, old[y][at][2], new[y][at][2], line(old[y]):sub(1, 60))) end
    end
  end
  local off = 0
  for l = 1, math.min(rows, rows2) do
    if old_places[l] ~= new_places[l] then
      off = off + 1
      if off <= (tonumber(vim.env.MOST) or 8) then print(("  row %d: cursor and text\n    old %s\n    new %s"):format(l, old_places[l], new_places[l])) end
    end
  end
  if rows ~= rows2 then print(("  %d rows, now %d"):format(rows, rows2)) chars = chars + 1 end
  print(("%s %s, %d wide: %d rows, %d other characters, %d other colours, %d other texts or cursor places"):format(chars + colours + off == 0 and "ok  " or "FAIL", name, cols, rows, chars, colours, off))
  bad = bad + chars + colours + off
end

-- (tests/same.sh knows how wide each is)
local CASES = {
  { "folded", 140, {} },
  { "all open", 140, { open = { ["work:u1"] = true, ["work:q1"] = true, a2 = true, a3 = true, a4 = true, h0 = true, h1 = true, c1 = true }, quotes = { u2 = { true } } } },
  { "all open", 74, { open = { ["work:u1"] = true, ["work:q1"] = true, a2 = true, a3 = true, a4 = true, h0 = true, h1 = true, c1 = true } } },
  { "a turn closed", 100, { closed = { u1 = true } } },
  { "thinking", 110, { items = { ITEMS[1], item("thought", "l1", { text = "Let me see\n\nwhat **this** is", live = true }) } } },
  { "answering", 110, { items = { ITEMS[1], ITEMS[4], ITEMS[5], item("text", "l2", { text = LONG .. "\n\n- one\n- two", live = true }) } } },
  { "a tool running", 110, { items = { ITEMS[1], ITEMS[2], ITEMS[3], ITEMS[4], tool("l3", "Bash", { hint = "make", output = false }) } } },
}
local function question(answer) return tool("s1", "AskUserQuestion", { output = answer ~= nil and { body = "", lang = "" } or false, ask = { questions = {
  { header = "Colour", question = "Which colour should " .. LONG, options = { { label = "Red", description = "as it was" }, { label = "Blue", description = LONG }, { label = "None", description = "" } }, answer = answer and "Blue, my own " .. LONG or nil, note = answer and LONG or nil },
  { header = "", question = "And where?", multi = true, options = { { label = "Here", description = "near" }, { label = "There", description = "" } }, answer = answer and "Here, There" or nil } } } }) end
local function approval(answer) return tool("s2", "Bash", { output = answer and { body = "", lang = "" } or false, ask = { permission = true, no_other = true, title = "Run make " .. ("all "):rep(40), questions = {
  { header = "", question = "Run make?", options = { { label = "Yes", description = "" }, { label = "No", description = "tell it why" } }, answer = answer and "Yes" or nil } } } }) end
CASES[8] = { "asked, nothing picked; an approval", 100, { items = { ITEMS[1], ITEMS[3], ITEMS[4], question(), approval() } } }
CASES[9] = { "asked, some picked, being sent", 60, { picks = { s1 = { { set = {}, other = "my\nown words" }, { set = { [2] = true } } } }, sending = "s1", items = { ITEMS[1], question() } } }
CASES[10] = { "answered, one open", 100, { open = { s1 = true }, items = { ITEMS[1], ITEMS[3], question(true), ITEMS[4], approval(true) } } }
CASES[11] = { "answered, all open", 70, { open = { s1 = true, s2 = true, ["work:u1"] = true }, items = { ITEMS[1], ITEMS[3], question(true), ITEMS[4], approval(true), ITEMS[5] } } }
local NOW, RUNS = os.time(), tool("l3", "Bash", { hint = "make", output = false })
local function state(name, cols, items, x) CASES[#CASES + 1] = { name, cols, { items = items, status = x, now = NOW } } end
state("working", 90, { ITEMS[1] }, { state = "working", since = NOW, activity = "thinking " .. ("hard "):rep(30), speed = "~40 tok/s · ↓ 1.2k tok" })
state("working, a tool", 90, { ITEMS[1], RUNS }, { state = "working", since = NOW, activity = "Bash · make" })
state("compacting", 90, { ITEMS[1], item("compact", "c2", { trigger = "auto", pre = 150000 }) }, { state = "compacting", since = NOW })
state("waiting", 90, { ITEMS[1], question() }, { state = "waiting", since = NOW, activity = "asks you" })
state("answering", 90, { ITEMS[1], question() }, { state = "answering", header = "Colour" })
state("done", 90, { ITEMS[1], ITEMS[4], ITEMS[16], ITEMS[20] }, { state = "done", took = 3725, speed = "↓ 1.2k tok" })
state("interrupted", 90, { ITEMS[1], ITEMS[4] }, { state = "interrupted", took = 65 })
state("error", 90, { ITEMS[1] }, { state = "error", error = "the agent ended: " .. ("no such thing, "):rep(20), took = 5 })
state("recording", 90, { ITEMS[1] }, { state = "recording" })
local function panel(name, cols, x) CASES[#CASES + 1] = { name, cols, { items = { ITEMS[1], ITEMS[14] }, panel = x, status = { state = "done", took = 5 }, now = NOW } } end
panel("picking", 90, { title = "Model", side = "effort", sel = 3, items = { { label = "Default", desc = "the plan's own" }, { label = "Opus", desc = "for hard things", current = true }, { label = "Haiku", desc = ("quick "):rep(30) },
  { label = "d" }, { label = "e" }, { label = "f" }, { label = "g" }, { label = "h" }, { label = "i" }, { label = "the tenth", desc = ("long "):rep(30) } }, extra = { { "  Effort:  ", "HellionDim" }, { "low", "HellionDim" }, { " · ", "HellionRule" }, { "[high]", "HellionHeading" } } })
panel("usage", 90, { title = "Usage", usage = true, items = { { label = "5 hours", used = 96, desc = "96% used · resets 01:20" }, { label = "Week", used = 45, desc = "45% used" }, { label = "Spend", desc = "none" } } })
local function rewinding(name, cols, id, sel, files)
  local plan = { how = "cut", files = files }
  local items, notes = require("hellion.rewind").choices(plan, ITEMS, id)
  CASES[#CASES + 1] = { name, cols, { plan = plan, panel = { into = id, items = sel and items or {}, notes = sel and notes, sel = sel or 1, label = sel and "rewind to before this · <CR> pick · x cancel · " or "rewind · finding… · x cancel · " } } }
end
rewinding("rewind, files", 110, "u1", 2, { { path = "lua/a_b_c.lua", ["do"] = "restore" }, { path = "new.lua", ["do"] = "delete" }, { path = "~/x.bin", ["do"] = "skip", why = "too large" } })
rewinding("rewind, no files", 90, "u2", 1, {})
rewinding("rewind, finding", 90, "u2", nil, {})
local function viewing(name, cols, view, items) CASES[#CASES + 1] = { name, cols, { view = vim.tbl_extend("force", { id = "t1", start = NOW - 75, state = "running" }, view), items = items, now = NOW } } end
viewing("an agent at work", 100, { kind = "agent", title = "look for the leak", type = "Explore", model = "haiku", tools = 3, tokens = 45200, now = "Read · a.lua" }, { ITEMS[1], ITEMS[3], ITEMS[4], ITEMS[5] })
viewing("an agent that is done", 70, { kind = "agent", title = "look", type = "Explore", tools = 1, done = true, ended = NOW, state = "done" }, { item("text", "r1", { text = ANSWER }) })
viewing("a shell", 90, { kind = "shell", title = "build it all", command = "make all && " .. ("echo done "):rep(5), body = "one\n  two\n" .. ("wide "):rep(9) .. "\nlast" }, {})
viewing("a shell that failed", 90, { kind = "shell", title = "build it all", command = "make", done = true, bad = true, ended = NOW, last = "exit 2", state = "failed", body = "" }, {})
local path, only = vim.env.TRANSCRIPT, tonumber(vim.env.ONLY)
if path then -- a real one: folded and open
  ITEMS = dofile("tests/transcript.lua")(path, tonumber(vim.env.ITEMS) or 400)
  local open = {}
  for _, it in ipairs(ITEMS) do open[it.id], open["work:" .. it.id] = true, true end
  open["work:start"] = true
  compare("real, folded", vim.o.columns, { items = ITEMS })
  compare("real, open", vim.o.columns, { items = ITEMS, open = open })
else
  local list = only and { CASES[only] } or CASES
  for _, c in ipairs(list) do
    c[3].items = c[3].items or ITEMS
    for _, it in ipairs(c[3].items) do if it.output == false then it.output = nil end end
    compare(c[1], tonumber(vim.env.WIDE) or c[2], c[3])
  end
end
finish(bad == 0 and 0 or 1)

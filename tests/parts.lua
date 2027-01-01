-- What the ui decides, without a window.   nvim --clean --headless -l tests/parts.lua
local root = vim.fn.getcwd()
vim.opt.rtp:prepend(root)
local engine = vim.env.HELLION_ENGINE or (root .. "/engine")
package.path = engine .. "/lua/?.lua;" .. engine .. "/lua/?/init.lua;" .. package.path
local ask, passing, acts = require("hellion.ui.ask"), require("hellion.ui.passing"), require("hellion.ui.acts")
local function eq(got, want, what) if not vim.deep_equal(got, want) then error(what .. "\n  got  " .. vim.inspect(got) .. "\n  want " .. vim.inspect(want), 2) end end

local one = { ask = { questions = { { question = "?", options = { { label = "A" }, { label = "B" } } } } } }
local many = { ask = { questions = { { question = "?", multi = true, options = { { label = "A" }, { label = "B" } } }, { question = "?", options = { { label = "C" } } } } } }
local p, what = ask.choose(one, nil, { q = 1, i = 2 })
eq({ p, what }, { { { set = { [2] = true } } }, "send" }, "one question: picking sends")
p, what = ask.choose(one, nil, { q = 1, i = 3 })
eq(what, "write", "the row after the options: your own words")
p, what = ask.write(one, p, 1, "mine")
eq({ p, what }, { { { set = {}, other = "mine" } }, "send" }, "your own words are the answer")
eq(select(2, ask.write(one, nil, 1, "")), nil, "no words, no answer")
p, what = ask.choose(many, nil, { q = 1, i = 1 })
eq(what, nil, "several: nothing is sent yet")
p = ask.choose(many, p, { q = 1, i = 2 }) p = ask.choose(many, p, { q = 1, i = 1 })
eq(p, { { set = { [2] = true } } }, "picked twice is not picked")
eq(select(2, ask.choose(many, p, { send = true })), "missing", "not each has an answer")
p = ask.choose(many, p, { q = 2, i = 1 })
eq(select(2, ask.choose(many, p, { send = true })), "send", "all have")

-- a way for each change
local function how(c, before, after, act) local out = passing({ c }, before, after, act) return out[1].how or "at once" end
local folded, moved = { set = "b", step = "n1" }, { set = "b", step = "n2" }
local call, text = { set = "c", under = "b", call = true }, { set = "n2", under = "b" }
eq(how(call, { folded }, { folded, call }), "join", "a call joins the step")
eq(how(text, { folded }, { moved, text }), "swap", "a new step")
eq(how(call, { folded }, { moved, text, call }), "join", "its calls come after it")
eq(how({ set = "c", hidden = true }, { folded, call }, { moved, text, vim.tbl_extend("force", call, { hidden = true }) }), "swap", "the old ones leave with their step")
eq(how({ set = "a", hidden = false }, { folded, { set = "a", hidden = true } }, { { set = "b", step = "a" }, { set = "a", hidden = false } }), "swap", "the answer takes the step's place")
eq(how({ set = "c" }, { { set = "c", running = true } }, { { set = "c" } }), { change = "hellion.done" }, "a call that ends")
eq(how({ set = "c", call = true }, {}, { { set = "c", call = true } }), "come", "a call")
eq(how({ append = "a", text = "x" }, { text }, { text }), "at once", "text has its own pace")
eq(how({ set = "t", open = true }, { { set = "t", turn = "turn" } }, { { set = "t", turn = "turn" } }, "toggle"), { rows = "roll", change = "turn" }, "opened by hand")
-- what keys open and close
local function call(id) return { id = id, kind = "tool", name = "Read", input = { body = "in" }, output = { body = "out" } } end
local s = { open = {}, closed = {}, quotes = {}, items = { { id = "u", kind = "user", text = "why" }, { id = "n", kind = "text", text = "first" }, call("a"), call("b"), { id = "x", kind = "text", text = "so" }, { id = "v", kind = "user", text = "ok" } } }
eq({ acts.toggle(s, "a/in"), s.open }, { "a", { a = true } }, "a call, from its inside")
eq({ acts.toggle(s, "n"), s.open["work:u"] }, { "work:u", true }, "what was said between calls: its block")
eq({ acts.toggle(s, "x"), s.closed }, { "u", { u = true } }, "the answer: its turn")
eq({ acts.toggle(s, "u", { quote = 2 }), s.quotes }, { nil, { u = { [2] = true } } }, "a quote in what you said")
eq({ acts.fold_all(s, "turns", "v"), s.closed }, { "v", { u = true, v = true } }, "only what you said")
eq({ acts.fold_all(s, "reset", "a"), s.closed, s.open }, { "u", {}, {} }, "as it was")
eq({ acts.fold_all(s, "work_open", "a"), s.open }, { "work:u", { ["work:u"] = true } }, "every block")
eq({ acts.text(s, "a") }, { "in\n\nout", "Read" }, "copied: a call") eq({ acts.text(s, "x") }, { "first\n\nso", "answer" }, "copied: the answer")
print("ok   what is picked, what is sent, what moves how")
-- the lists to pick from
local picks, reading = require("hellion.picks"), require("hellion.reading")
local facts = { provider = "claude", folder = "/a/here", state = "idle", limits = { { poolId = "plan", meters = { { label = "5 hours", usedPercent = 41.6, resetsAt = "2026-01-01T10:00:00Z" } } } }, options = {
  { id = "model", what = "model", name = "Model", value = "o", choices = { { value = "o", name = "Opus" }, { value = "h", name = "Haiku" } } },
  { id = "e", what = "thought_level", name = "Effort", value = "low", choices = { { value = "low", name = "Low" }, { value = "high", name = "High" } } } } }
eq({ picks.beside(facts, 1), picks.beside(facts, -1) }, { { "set", "e", "high" } }, "more effort; less there is not")
eq(vim.tbl_map(function(x) return { x.label, x.act } end, picks.settings(facts).items), { { "Model", { "open", "model" } }, { "Effort", { "open", "option", "e" } }, { "Usage", { "open", "usage" } }, { "Sessions", { "sessions" } } }, "settings")
local at = reading.iso("2026-01-01T10:00:00Z")
eq(picks.usage(facts, nil, at - 60).items, { { label = "5 hours", used = 41.6, desc = "42% used · resets " .. os.date("%H:%M", at) } }, "usage")
eq({ picks.usage({}, nil, 0) }, { nil, "The agent has not reported usage yet" }, "no usage")
eq({ picks.command(facts, "/model hai") }, { { "set", "model", "h" } }, "a command that sets") eq({ picks.command(facts, "/effort") }, { { "open", "option", "effort" } }, "one that asks")
eq({ picks.command(facts, "/clear") }, { { "new" } }, "anew") eq({ picks.command(facts, "/fast") }, {}, "not ours") eq({ picks.command(facts, "/model none") }, {}, "no such model: the agent's")
eq((picks.command({ state = "working" }, "/clear")), nil, "not while it works")
eq(reading.draft({ parts = { { text = "a\nb " }, { image = "/f" }, { paste = "x\ny" } } }), { lines = { "a", "b [Image #1]x", "y" }, images = { "/f" }, pastes = { { 1, 12, 2, 1 } }, cursor = { 3, 1 } }, "what came back, in the box again")
local known = vim.tbl_extend("force", facts, { commands = { { name = "model", about = "theirs" }, { name = "compact", about = "shorten", takes = "[what]" }, { name = "config", about = "theirs" } },
  accounts = { { name = "default", about = "a@b.c", label = "a@b.c", current = true }, { name = "work", about = "d@e.f", label = "work (d@e.f)", folder = "/w" } } })
eq(vim.tbl_map(function(c) return c.name .. (c.also and "*" or "") end, picks.commands(known)), { "model", "effort", "account", "usage", "settings", "config*", "sessions", "resume*", "clear", "new*", "reset*", "compact" }, "ours, then theirs; none twice")
eq(vim.tbl_map(function(c) return c.name end, picks.commands({})), { "settings", "config", "sessions", "resume", "clear", "new", "reset" }, "before the agent is there")
local match = require("hellion.ui.draft").matching
eq({ #match(picks.commands(known), "", nil), match(picks.commands(known), "res", nil)[1].name }, { 8, "resume" }, "other names are found by typing only")
eq({ picks.command(known, "/account WORK"), picks.command(known, "/account next"), picks.command(known, "/account d@e"), picks.command(known, "/account") }, { { "account", "/w" }, { "account", "/w" }, { "account", "/w" }, { "open", "account" } }, "an account")
eq({ picks.command(known, "/account nobody") }, { nil, "No such account: nobody" }, "no such account")
print("ok   the lists to pick from, the commands for them")
-- going back
local choices = require("hellion.rewind").choices
local function labels(...) return vim.tbl_map(function(x) return x.label end, (choices(...))) end
local said = { { id = "u", kind = "user", ts = "10:00" }, { id = "t", kind = "tool" }, { id = "o", kind = "user", own = true }, { id = "v", kind = "user", ts = "" } }
eq(labels({ how = "cut", files = { { path = "a", ["do"] = "restore" } } }, said, "u"), { "Restore code and conversation", "Restore conversation", "Restore code", "Never mind" }, "all of it")
eq(labels({ how = "anew", files = { { path = "a", ["do"] = "skip" } } }, said, "u"), { "Restore conversation", "Never mind" }, "a file that is lost is nothing to restore")
eq(labels({ how = "none", files = {} }, said, "u"), { "Edit message", "Never mind" }, "an agent that can't")
eq(select(2, choices({ how = "cut", files = {} }, said, "u")), { { "drops conversation from 10:00 (2 turns, 1 tool call)", warn = true }, { "code: no code changed since" } }, "what goes")
-- speed, throbbers, and defensive guards
local speed = require("hellion.speed")
local sp = speed.new()
sp:wrote(400, 1000)
eq(sp:text(1000, true), "~100 tok/s · ↓ ~100 tok", "live speed")
sp:wrote(200, 1200)
eq(sp:text(1200, false), "↓ ~150 tok", "final total flushes without stale tok/s")
eq(sp:text(3000, true), "↓ ~150 tok", "stale rate clears after idle window")
local status = require("hellion.ui.status")
local st_th = status.describe({ items = { { id = "th1", kind = "thought", live = true, text = "hmm" } }, status = { state = "working", since = 10 }, now = 15 })
eq(st_th.parts[2].beat, { "hellion.thought" }, "status row breathes while thinking")
local st_start = status.describe({ items = {}, status = { state = "starting" } })
eq({ st_start.parts[2].beat, st_start.parts[4][1] }, { { "hellion.spinner" }, "starting" }, "starting shows spinner and starting, not working")
local st_unk = status.describe({ items = {}, status = { state = "stopped" } })
assert(st_unk and st_unk.parts[3][1] == "stopped", "unknown ended state does not crash")
local talk = require("hellion.ui.conversation")
local nodes = talk.describe({ working = true, open = { ["work:u1"] = true }, items = {
  { id = "u1", kind = "user", text = "hi", ts = "01:00" },
  { id = "t1", kind = "tool", name = "Bash", hint = "ls" },
  { id = "th1", kind = "thought", text = "hmm", live = true },
} })
local by_id = {}
for _, n in ipairs(nodes) do by_id[n.set] = n end
eq(by_id.th1.parts[1].beat, { "hellion.thought" }, "thought head has throbber")
eq(by_id.t1.parts[1].beat, { "hellion.tool" }, "tool row has throbber")
local wh_beat
for _, p in ipairs(by_id["work:u1"].parts) do if p.beat then wh_beat = p.beat end end
eq(wh_beat, { "hellion.tool" }, "open work header has tool throbber")
local T_things = require("hellion.daemon.things").new()
T_things:joined({ n = 1, things = { { thing = "session", id = "session", set = { context = { used = 10, size = 0 } } } } })
eq(reading.new(T_things):facts().context, nil, "context.size == 0 does not divide by zero")
print("ok   speed, throbbers, and defensive guards")
eq(select(2, choices({ how = "cut", files = {} }, said, "v"))[1], { "drops conversation (this turn)" }, "the last one")
eq({ require("hellion.rewind").done({ restored = 1, removed = 2, ["not"] = { "x (gone)" } }) }, { "1 file restored, 2 files deleted, not restored: x (gone)", true }, "said after")
-- vim.NIL defensive handling in rewind
local rw = require("hellion.rewind")
local nil_opts, nil_notes = rw.choices({ how = "cut", files = vim.NIL, unseen = vim.NIL }, { { id = "u1", kind = "user", ts = "10:00" } }, "u1")
assert(#nil_opts >= 2, "rewind handles vim.NIL files")
assert(not vim.iter(nil_notes):any(function(n) return n[1]:find("before this session") end), "vim.NIL unseen is not truthy")
local nil_msg, nil_lost = rw.done({ restored = vim.NIL, removed = vim.NIL, ["not"] = vim.NIL })
assert(nil_msg == nil and not nil_lost, "rewind.done handles vim.NIL")

-- reading.iso DST-independent UTC math + offset support
eq(reading.iso("1970-01-01T00:00:00Z"), 0, "epoch")
eq(reading.iso("2026-07-01T12:00:00Z"), 1782907200, "summer utc")
eq(reading.iso("2026-07-01T14:00:00+02:00"), 1782907200, "plus offset")
eq(reading.iso("2026-07-01T07:00:00-05:00"), 1782907200, "minus offset")

-- draft.parts merges overlapping paste ranges
local draft = require("hellion.ui.draft")
local merged_parts = draft.parts({ "hello world!" }, { { 0, 0, 0, 6 }, { 0, 3, 0, 11 } })
eq(#merged_parts, 2, "merged paste count")
eq(merged_parts[1], { "hello world", true }, "merged paste text")
eq(merged_parts[2], { "!", false }, "tail text")

-- bar handles empty facts and negative context cleanly
local bar = require("hellion.ui.bar")
local empty_bar = bar.line({}, 80, "1/1", 0, vim.fn.strdisplaywidth)
assert(not empty_bar:find(" · ", 1, true), "empty bar has no stray dot separator")
local neg_bar = bar.line({ context = -10 }, 80, "1/1", 0, vim.fn.strdisplaywidth)
assert(neg_bar:find("────────", 1, true) and not neg_bar:find("─────────", 1, true), "negative context clamps to 8 dashes")

-- ask does not duplicate comma-containing single-select option as "other"
local ask_nodes = {}
ask.describe({ id = "q_comma", output = { body = "", lang = "" }, ask = { questions = {
  { header = "H", question = "Ok?", multi = false, options = { { label = "Yes, always", description = "" } }, answer = "Yes, always" }
} } }, function(id, n) ask_nodes[id] = n end, { open = { q_comma = true } })
assert(ask_nodes["q_comma/1/own"] == nil, "comma option label must not render duplicate own row")

-- header narrow truncation with multi-part and CJK stays within room
require("hellion.ui.header")
local hrows = require("engine").blocks.kinds["hellion.header"]({ label = "claude", model = { name = "Opus", effort = "very-long-effort-name" }, cwd = "/tmp/日本語テストディレクトリ" }, "", 20)
for _, r in ipairs(hrows) do assert(vim.fn.strdisplaywidth(r) <= 20, "header row overflowed narrow width: " .. r) end

-- settings toggles, reveal modes, live thoughts, thought_bottom, status_fade bloom, and image marks
local motion_ui = require("hellion.ui.motion")
local with_prefs = vim.tbl_extend("force", facts, { prefs = { thought_live = false, thought_bottom = true, preset = "snappy", reveal = "word" } })
local pref_labels = vim.tbl_map(function(x) return x.label end, picks.settings(with_prefs).items)
assert(vim.tbl_contains(pref_labels, "Live thoughts") and vim.tbl_contains(pref_labels, "Thought bar") and vim.tbl_contains(pref_labels, "Animations") and vim.tbl_contains(pref_labels, "Stream reveal"), "settings includes UI toggles")
eq(motion_ui.cycle_reveal(), "char", "reveal cycles word -> char")
eq(motion_ui.cycle_reveal(), "instant", "reveal cycles char -> instant")
eq(require("engine").motion.paces["hellion.words"]("hello world", 0, { live = true, still = 0 }), 11, "instant reveal returns all")
eq(motion_ui.cycle_reveal(), "word", "reveal wraps back to word")
local st_top = status.describe({ thought_bottom = false, items = { { id = "th1", kind = "thought", live = true, text = "hmm" } }, status = { state = "working", since = 10, activity = "thinking" }, now = 15 })
eq(st_top.parts[2].beat, { "hellion.spinner" }, "thought_bottom = false keeps spinner in status row")
local st_bloom = status.describe({ status_fade = { at = 1000, done = true }, items = {}, status = { state = "done", took = 3 } })
eq(st_bloom.parts[2].beat, { "hellion.status_fade", { at = 1000, done = true } }, "status transition attaches fade beat")
local b_hl, _, b_more = require("engine").motion.beats["hellion.status_fade"].at(1050, "✓ ", { at = 1000, done = true }, 1050)
assert(b_hl and b_more == true, "status_fade active during 180ms")
local _, _, b_done = require("engine").motion.beats["hellion.status_fade"].at(1300, "✓ ", { at = 1000, done = true }, 1300)
eq(b_done, false, "status_fade stops after 180ms")
local live_nodes = talk.describe({ working = true, thought_live = true, items = { { id = "u1", kind = "user", text = "hi", ts = "01:00" }, { id = "th1", kind = "thought", text = "hmm", live = true } } })
local live_by_id = {}
for _, n in ipairs(live_nodes) do live_by_id[n.set] = n end
eq(live_by_id.th1.open, true, "thought_live = true expands live thought")
local msg_rows, _, _, _, _, msg_marks = require("engine").blocks.kinds["hellion.message"]({ bar = "HellionUserBar", base = "HellionUser" }, "see [Image #1]", 60, 2)
local found_img = false
for _, m in pairs(msg_marks or {}) do if m.imgs and m.imgs[1][3] == 1 then found_img = true end end
assert(found_img, "message marks track [Image #1] for <CR> peek")

-- reply pure helpers
local reply = require("hellion.reply")
eq(reply.quote_lines("a\n\nb"), { "> a", ">", "> b" }, "quote_lines")
eq(reply.extract({ "hello world" }, 6, 11, false), "world", "extract charwise")
eq(reply.extract({ "  ", "first", "second", "" }, 0, 0, true), "first\nsecond", "extract linewise trims blank ends")
local exp, did = reply.expand({ "↪1", "my reply", "", "↪2", "second" }, { [1] = { quote = "quoted one" }, [2] = { quote = "line a\nline b" } })
eq({ did, exp }, { true, { "> quoted one", "", "my reply", "", "> line a", "> line b", "", "second" } }, "expand replaces ↪N with blockquotes")

print("ok   going back: what is offered, what it says")

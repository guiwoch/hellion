-- What the ui decides, without a window.   nvim --clean --headless -l tests/parts.lua
vim.opt.rtp:prepend(vim.fn.getcwd())
local engine = vim.env.HELLION_ENGINE or vim.uv.os_homedir() .. "/src/engine"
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
eq(select(2, choices({ how = "cut", files = {} }, said, "v"))[1], { "drops conversation (this turn)" }, "the last one")
eq({ require("hellion.rewind").done({ restored = 1, removed = 2, ["not"] = { "x (gone)" } }) }, { "1 file restored, 2 files deleted, not restored: x (gone)", true }, "said after")
print("ok   going back: what is offered, what it says")

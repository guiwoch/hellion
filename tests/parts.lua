-- What the ui decides, without a window.   nvim --clean --headless -l tests/parts.lua
vim.opt.rtp:prepend(vim.fn.getcwd())
local engine = vim.env.HELLION_ENGINE or vim.uv.os_homedir() .. "/src/engine"
package.path = engine .. "/lua/?.lua;" .. engine .. "/lua/?/init.lua;" .. package.path
local ask, passing = require("hellion.ui.ask"), require("hellion.ui.passing")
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
print("ok   what is picked, what is sent, what moves how")

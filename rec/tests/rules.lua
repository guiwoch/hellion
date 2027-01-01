-- each rule: found when it is there, silent when it isn't
local T = dofile(vim.fs.dirname(arg[0]) .. "/lib.lua")
local load, rules = require("rec.load"), require("rec.rules")
local function found(name, rule, screens, events) return rules.run(load.read(T.recording(name, screens, events)), { rule }) end
local A, B, C, D = "alpha line of text", "bravo line of text", "charlie line of text", "delta line of text"
local function key(t, k) return { s = "key", t = t, n = k } end
local function mem(t, mb) return { s = "machine", t = t, procs = { { pid = 1, name = "nvim", mb = mb, cpu = 1 } } } end

T.done({
  { "bounce: down then up", function()
    local p = found("b1", "bounce", { { 0, "", "", A, B, C }, { 100, "", "", "", A, B, C }, { 102, A, B, C } }, { key(95, "<CR>") })
    T.eq(#p, 1)
    T.has(p[1].text, "down 1, then up 3, 2 ms apart (5 ms after <CR>)")
  end },
  { "bounce: not for one direction, nor much later", function()
    T.eq(#found("b2", "bounce", { { 0, "", "", A, B }, { 50, "", A, B }, { 100, A, B } }), 0)
    T.eq(#found("b3", "bounce", { { 0, "", A, B }, { 100, "", "", A, B }, { 900, "", A, B } }), 0)
  end },
  { "flicker: gone and back", function()
    local p = found("f1", "flicker", { { 0, A, B, C, D }, { 100, A, D }, { 140, A, B, C, D } })
    T.eq(#p, 1)
    T.has(p[1].text, "2 rows gone for 40 ms")
  end },
  { "flicker: not for moving, nor for a slow return", function()
    T.eq(#found("f2", "flicker", { { 0, A, B, C }, { 50, "", A, B, C }, { 90, A, B, C } }), 0)
    T.eq(#found("f3", "flicker", { { 0, A, B }, { 50, A }, { 900, A, B } }), 0)
  end },
  { "flicker: not when another row that reads the same comes in", function()
    T.eq(#found("f4", "flicker", { { 0, A, B, C, D, "echo line of text" }, { 50, B, C, D, "echo line of text", "" }, { 90, B, C, D, "echo line of text", A } }), 0)
  end },
  { "flicker: gone while the rest moved", function()
    T.eq(#found("f5", "flicker", { { 0, A, B, C, D, "" }, { 50, "", A, C, D, "" }, { 90, "", A, B, C, D } }), 1)
  end },
  { "blank screen between two full ones", function()
    T.eq(#found("k1", "blank", { { 0, A, B, C, D }, { 50 }, { 80, A, B, C, D } }), 1)
    T.eq(#found("k2", "blank", { { 0 }, { 50, A, B, C, D } }), 0)
  end },
  { "slow key", function()
    T.has(found("s1", "slow key", { { 0, A }, { 400, A, B } }, { key(100, "x") })[1].text, "x: first change after 300 ms")
    T.eq(#found("s2", "slow key", { { 0, A }, { 120, A, B } }, { key(100, "x") }), 0)
    T.eq(#found("s3", "slow key", { { 0, A }, { 5000, A, B } }, { key(100, "x") }), 0)
    -- Cursor-only move right after key must not false-positive on a later unrelated text frame
    local rec = { frames = { { t = 0, lines = { [0] = A }, h = 1 }, { t = 400, lines = { [0] = B }, h = 1 } }, moves = { 105 }, events = { key(100, "j") } }
    T.eq(#rules.run(rec, { "slow key" }), 0)
  end },
  { "waiting: answered late, never, and in time", function()
    local function q(t, n, id) return { s = "acp", t = t, n = n, d = { id = id, what = "rewind" } } end
    local p = found("w1", "waiting", { { 0, A } }, { q(10, "request", 1), q(5010, "answer", 1), q(20, "request", 2), q(30, "request", 3), q(40, "answer", 3), q(9000, "x", 9) })
    T.eq(vim.tbl_map(function(x) return x.text end, p), { "rewind: answered after 5.0 s", "rewind: never answered" })
  end },
  { "memory", function()
    T.has(found("m1", "memory", { { 0, A } }, { mem(0, 50), mem(9000, 400) })[1].text, "from 50 to 400 MB")
    T.eq(#found("m2", "memory", { { 0, A } }, { mem(0, 50), mem(9000, 60) }), 0)
  end },
  { "a new rule is one entry", function()
    rules.add("mine", "any recording", function() return { { t = 1, text = "here" } } end)
    T.eq(found("n1", "mine", { { 0, A } })[1].rule, "mine")
  end },
})

-- nvim --clean --headless -c "luafile tests/bench.lua": times with drawing, against their limits
local T = dofile("tests/lib.lua")
local E = require("engine")
local hr, api = vim.uv.hrtime, vim.api
vim.o.termguicolors, vim.o.laststatus, vim.o.columns, vim.o.lines = true, 0, 150, 45
local bad = 0
local function say(name, limit, t)
  table.sort(t)
  local p95 = t[math.ceil(#t * .95)]
  if p95 > limit then bad = 1 end
  io.stdout:write(("%s %-42s median %6.2f  p95 %6.2f  worst %6.2f  limit %d ms\n"):format(p95 > limit and "FAIL" or "ok  ", name, t[math.ceil(#t / 2)], p95, t[#t], limit))
end
local d = E.new() d.manual = true
local clock = 0
local function time(changes) local a = hr() if changes then d:apply(changes) end clock = clock + 16 local q, m = d:frame(clock) vim.cmd.redraw() return (hr() - a) / 1e6, q, m end
local function rest() local t = {} repeat local ms, q, m = time() t[#t + 1] = ms until not q and not m return t end
local function mb() collectgarbage() collectgarbage() return vim.uv.resident_set_memory() / 1048576 end
local r, c = T.rng(1), {}
for i = 1, 170 do T.turn(c, i, r, true) end
local v = d:view({ follow = true })
say("first screen", 30, { (time(c)) })
say("  the rest, per slice", 8, rest())
io.stdout:write(("     %d rows, %d nodes\n"):format(v.flow:total(), #c))
local function stream(id, bytes, motion)
  time({ { set = id, kind = "markdown", live = true, text = "", gap = 1, motion = motion } })
  local t, n = {}, 0
  while n < bytes do for w in T.answer(r):gmatch("%S+%s*") do n = n + #w t[#t + 1] = time({ { append = id, text = w } }) end end
  return t
end
say("a streamed word", 2, stream("s1", 20000, false))
say("a streamed word, fading in", 4, stream("s2", 20000))
rest()
local before = mb()
say("a word of a 130 KB message", 2, stream("s3", 130000, false))
local more = mb() - before
if more > 8 then bad = 1 end
io.stdout:write(("%s   memory for it: %.1f MB, limit 8\n"):format(more > 8 and "FAIL" or "ok  ", more))
local o, x = {}, {}
for i = 10, 160, 5 do
  local id = "t" .. i .. "/w"
  d:reveal(v, id, "centre") rest()
  x[#x + 1] = time({ { set = id, open = false } })
  o[#o + 1] = time({ { set = id, open = true } }) rest()
end
say("close an old block", 8, x) say("open an old block", 8, o)
local m = {}
for i = 10, 160, 10 do
  local id = "t" .. i .. "/w"
  d:reveal(v, id, "centre") rest()
  for _, open in ipairs({ false, true }) do
    d:apply({ { set = id, open = open } }, "roll")
    vim.list_extend(m, rest())
  end
end
say("a block rolling open and shut, per frame", 8, m)
m = {}
for i = 1, 5 do
  d:apply({ { set = "t160/w", hidden = i % 2 == 1 } }, "swap")
  vim.list_extend(m, rest())
end
say("a swap, per frame", 8, m)
local big = { { set = "big", kind = "line", text = "big", open = false } }
for i = 1, 300 do big[#big + 1] = { set = "big" .. i, under = "big", kind = "diff", text = T.diff(r, 20) } end
time(big) rest()
say("open a block of 6000 rows", 8, { (time({ { set = "big", open = true } })) })
rest()
for _, open in ipairs({ false, true }) do
  d:apply({ { set = "big", open = open } }, "roll")
  say(open and "  rolling open, per frame" or "  rolling shut, per frame", 8, rest())
end
vim.cmd("vsplit | wincmd p")
local z, q = {}, {}
for i, w in ipairs({ 100, 60, 120, 80, 40, 90 }) do
  d:reveal(v, "t" .. i * 20, "top") rest()
  api.nvim_win_set_width(v.win, w)
  z[#z + 1] = time()
  vim.list_extend(q, rest())
end
say("another width", 30, z) say("  the rest, per slice", 8, q)
io.stdout:flush()
os.exit(bad)

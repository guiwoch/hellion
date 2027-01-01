-- One turn played to today's Hellion and to the engine: when what is on screen changes, side by side.
-- nvim --clean --headless -l tests/screen.lua tests/moves.lua 90 40     [WHICH=old|new]
local root = vim.fn.getcwd()
vim.opt.rtp:prepend(root)
local engine = vim.env.HELLION_ENGINE or vim.uv.os_homedir() .. "/src/engine"
package.path = engine .. "/lua/?.lua;" .. engine .. "/lua/?/init.lua;" .. package.path
local api = vim.api
vim.o.termguicolors, vim.o.laststatus = true, 0
require("hellion.markdown").highlights()
local function item(kind, id, x) x.kind, x.id = kind, id return x end
local function tool(id, name, hint) return item("tool", id, { name = name, hint = hint }) end
local function done(it) it.output = { body = "ok", lang = "" } end
local items, by = {}, {}
local function add(it) items[#items + 1] = it by[it.id] = it return it end
local S, act
-- { ms, what happens }
local SCRIPT = {
  { 0, function() add(item("user", "u1", { ts = "20:28", text = "Fix it" })) add(item("text", "n1", { text = "I look at the files." })) end },
  { 300, function() add(tool("a1", "Read", "one.lua")) end },
  { 700, function() done(by.a1) add(tool("a2", "Read", "two.lua")) end },
  { 1300, function() done(by.a2) add(item("text", "n2", { text = "Now the edit.", live = true })) end },
  { 1600, function() by.n2.live = nil add(tool("a3", "Edit", "two.lua")) end },
  { 2800, function() done(by.a3) end },
  { 3200, function() add(item("text", "n3", { text = "All is done.", live = true })) end },
  { 3500, function() by.n3.live = nil end },
  { 4700, function() act("work:u1", true) end },
  { 5400, function() act("work:u1", false) end },
  { 6000 },
}
local function look(win) -- each row's text, and how bright it is
  api.nvim__inspect_cell(1, 0, 0) vim.cmd("redraw!")
  local p, out = api.nvim_win_get_position(win), {}
  for y = 1, api.nvim_win_get_height(win) do
    local t, sum, n = {}, 0, 0
    for x = 1, 80 do
      local a = api.nvim__inspect_cell(1, p[1] + y - 1, p[2] + x - 1)
      t[x] = a[1]
      if a[1]:find("%S") then local c = (a[2] or {}).foreground or 0 n, sum = n + 1, sum + math.floor(c / 65536) + math.floor(c / 256) % 256 + c % 256 end
    end
    local s = table.concat(t):gsub("%s+$", "")
    if n > 0 and s ~= "~" and y > 8 then out[#out + 1] = { s, sum / n / 3 } end
  end
  return out
end
local function play(step, win)
  local t0, k, last, log = vim.uv.now(), 1, "", {}
  while true do
    local t = vim.uv.now() - t0
    if t >= SCRIPT[k][1] then if not SCRIPT[k][2] then break end SCRIPT[k][2]() step(true) k = k + 1 end
    vim.wait(15)
    vim.cmd.redraw()
    local rows = look(win)
    local key = {}
    for i, r in ipairs(rows) do key[i] = r[1] .. math.floor(r[2] / 12) end
    key = table.concat(key, "\n")
    if key ~= last then
      last = key
      local s = {}
      for i, r in ipairs(rows) do s[i] = ("%s(%d)"):format(r[1]:gsub("%s+", " "):sub(1, 26), r[2]) end
      log[#log + 1] = ("%5d  %s"):format(vim.uv.now() - t0, table.concat(s, " / "))
    end
  end
  return log
end

vim.cmd("enew")
local win = api.nvim_get_current_win()
for k, v in pairs({ number = false, wrap = true, linebreak = true, list = false, cursorline = false, signcolumn = "no" }) do vim.wo[k] = v end
if vim.env.WHICH == "old" then
  local render, anim = require("hellion.render"), require("hellion.anim")
  S = { win = win, buf = api.nvim_get_current_buf(), ns = api.nvim_create_namespace("old"), items = items, cache = {}, ASK = { picks = {}, epoch = 0 }, open_tools = {}, work_open = {}, turn_closed = {},
    diagram_source = {}, diagram_epoch = 0, open_quotes = {}, quote_epoch = 0, placed = {}, last_rows = {}, marks = {}, key_first = {}, turns = {}, live_key = "", following = true, work_hist_n = {},
    acp_label = "claude", model_label = { name = "Opus" }, cwd = "/tmp/x", spinner = { "x" }, effective = function() return "working" end, row_state = function() return "working" end, row_chunks = function() return nil, false end }
  S.redraw = function(o) render.redraw(S, o) end
  anim.attach(S)
  act = function(key, open)
    if open then S.work_open[key] = true anim.fold.start(S, key, "open", 0, -1, { scope = "work" })
    else anim.fold.start(S, key, "close", S.work_hist_n[key], 0, { scope = "work" }) S.work_open[key] = nil end
    S.anim_wake()
  end
  local seen = {}
  print("today") print(table.concat(play(function() for _, it in ipairs(items) do if not seen[it.id] then seen[it.id] = true if it.kind == "tool" then anim.enter.enqueue(S, it) end end end S.redraw() end, win), "\n"))
else
  local talk, sync, passing = require("hellion.ui.conversation"), require("hellion.ui.sync"), require("hellion.ui.passing")
  require("hellion.ui.motion").setup("snappy")
  local s, before, how = { items = items, open = {}, closed = {}, label = "claude", model = { name = "Opus" }, cwd = "/tmp/x", working = true }, {}, nil
  local doc = require("engine").new()
  doc:view({ win = win, follow = true })
  act = function(key, open) s.open[key] = open or nil how = "toggle" end
  print("engine") print(table.concat(play(function()
    local after = vim.deepcopy(talk.describe(s))
    local ch = sync(before, after)
    doc:apply(#before == 0 and ch or passing(ch, before, after, how))
    before, how = after, nil
  end, win), "\n"))
  if doc.refused then print(vim.inspect(doc.refused)) end
end
finish(0)

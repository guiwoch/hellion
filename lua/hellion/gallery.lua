-- Every state and movement of a conversation, played by a script instead of an agent:  hellion-next --gallery
-- A scene is a function(play): play.items, play:show(more, act), play:wait(ms), play:write(item, text), play:press(node). It is played until another key.
local motion = require("hellion.ui.motion")
local MODEL = { name = "Opus", effort = "High" }
local G = { PACE = 1, PRESETS = { "snappy", "expressive", "minimal", "off" }, scenes = {} }
local P = {}
P.__index = P

function P:wait(ms) -- (any pace but the agent's own is the preset's)
  local me = self.run
  vim.defer_fn(function() if self.gallery.run == me and self.gallery.talk.view:alive() then self.gallery:resume(me) end end, math.ceil(ms * G.PACE))
  coroutine.yield()
end
function P:show(x, act) self.gallery.talk:show(vim.tbl_extend("force", { items = vim.deepcopy(self.items) }, x or {}), act) end
function P:add(it) self.n = self.n + 1 it.id = it.id or "g" .. self.n self.items[#self.items + 1] = it return it end
function P:status(state, x) self:show({ working = state == "working", status = vim.tbl_extend("force", { state = state, since = (state == "working" or state == "waiting" or state == "compacting") and os.time() or nil }, x or {}) }) end
-- as an agent writes: some letters at a time
function P:write(kind, text)
  local it = self:add({ kind = kind, text = "", live = true })
  for i = 1, #text, 14 do
    it.text = text:sub(1, i + 13)
    self:show() self:wait(45)
  end
  it.live = nil
  self:show()
end
function P:tool(name, hint, ms, x)
  local it = self:add(vim.tbl_extend("force", { kind = "tool", name = name, hint = hint }, x or {}))
  self:status("working", { activity = name .. " · " .. hint }) self:wait(ms)
  it.output = { body = x and x.error and "error: no such file" or "one\ntwo\nthree", lang = "", error = x and x.error }
  self:show() self:wait(250)
  return it
end
function P:ask(text) self:add({ kind = "user", text = text, ts = os.date("%H:%M") }) self:show(nil) self.gallery:to_end() end

local function scene(name, fn) G.scenes[#G.scenes + 1] = { name = name, play = fn } end
local ANSWER = "The adapter starts **once** and is then kept:\n\n- a session that `ends early` leaves nothing behind\n- the view reads every row from the cache\n\n```lua\nlocal kept = require('cache').get(id)\nif kept then return kept end\n```\n\n| File | Lines |\n|---|---|\n| `cache.lua` | 12 |\n| `view.lua` | 3 |\n\nThe tests pass."

scene("a whole turn", function(p)
  p:ask("Why does the view start twice?")
  p:status("working", { activity = "thinking" }) p:wait(400)
  p:write("thought", "The view is made in two places. The second one may come from the cache being empty at the start, so the order matters here.")
  p:write("text", "The files first.")
  p:tool("Read", "lua/view.lua", 900) p:tool("Read", "lua/cache.lua", 500) p:tool("Grep", "start%(", 700)
  p:write("text", "The cache is filled too late. Changing the order:")
  p:tool("Edit", "lua/cache.lua", 800, { add = 2, rm = 1, diff = { { file = "lua/cache.lua", hunks = { { old = 8, new = 8, lines = { " local a = 1", "-local b = 2", "+local b = 3", "+local c = 4", " return a" } } } } } })
  p:tool("Bash", "make test", 1200, { input = { body = "make test", lang = "bash" } })
  p:write("text", ANSWER)
  p:status("done", { took = 74 })
end)
scene("a call that fails, a turn stopped", function(p)
  p:ask("Run the tests")
  p:tool("Bash", "make test", 900, { error = true, input = { body = "make test", lang = "bash" } })
  p:write("text", "The file is missing. Looking for")
  p:status("interrupted", { took = 6 })
end)
scene("opening and closing", function(p)
  p:ask("Why does the view start twice?")
  for _, f in ipairs({ "view.lua", "cache.lua", "init.lua" }) do p:add({ kind = "tool", name = "Read", hint = f, input = { body = f, lang = "" }, output = { body = "one\ntwo\nthree\nfour", lang = "" } }) end
  p:add({ kind = "text", text = ANSWER })
  p:status("done", { took = 12 }) p:wait(900)
  local talk, first = p.gallery.talk, p.items[1].id
  for _ = 1, 2 do
    for _, id in ipairs({ "work:" .. first, p.items[2].id, p.items[2].id, "work:" .. first, first, first }) do talk:toggled(require("hellion.ui.acts").toggle(talk.state, id)) p:wait(1100) end
  end
end)
scene("questions and an approval", function(p)
  p:ask("Set it up")
  p:add({ kind = "tool", name = "AskUserQuestion", hint = "", ask = { questions = {
    { header = "Storage", question = "Where should sessions be kept?", options = { { label = "Files", description = "one for each session" }, { label = "SQLite", description = "one database" } } },
    { header = "Extras", question = "Which parts are wanted?", multi = true, options = { { label = "Search", description = "" }, { label = "Export", description = "as Markdown" } } } } } })
  p:status("waiting", { activity = "question" }) p.gallery:to_end()
end)
scene("a list to pick from", function(p)
  p:ask("/model")
  p:status("done", { took = 3 })
  p.gallery.talk:panel({ title = "Model", sel = 1, side = "effort", pick = function() end, items = { { label = "Opus", desc = "for hard work", current = true }, { label = "Sonnet", desc = "for most work" }, { label = "Haiku", desc = "fast" } },
    extra = { { "  Effort:  ", "HellionDim" }, { "Low", "HellionDim" }, { " · ", "HellionRule" }, { "[High]", "HellionHeading" } } })
end)
scene("usage", function(p)
  p:ask("/usage")
  p.gallery.talk:panel({ title = "Usage", usage = true, items = { { label = "5 hours", used = 32, desc = "32% used · resets 18:00" }, { label = "7 days", used = 71, desc = "71% used · resets Mon 09:00" }, { label = "Opus", used = 94, desc = "94% used · resets Mon 09:00" } } })
end)
scene("each state of the last row", function(p)
  p:ask("Go on")
  p:add({ kind = "text", text = "Done so far." })
  for _, x in ipairs({ { "working", { activity = "thinking", speed = "~41 tok/s · ↓ 1.2k tok" } }, { "waiting", { activity = "approve rm -rf build" } }, { "compacting" }, { "answering", { header = "Storage" } }, { "recording" },
    { "done", { took = 74 } }, { "interrupted", { took = 5 } }, { "error", { error = "the agent ended: out of memory" } } }) do p:status(x[1], x[2]) p:wait(1800) end
end)

local M = {}
M.__index = M
function M:resume(run)
  local ok, why = coroutine.resume(run)
  if not ok then self.failed = why vim.notify(debug.traceback(run, why), vim.log.levels.ERROR) end
  if coroutine.status(run) == "dead" then self:line(true) end
end
function M:to_end() self.talk.doc:to_end(self.talk.view) end
function M:line(ended)
  if not vim.api.nvim_win_is_valid(self.talk.view.win) then return end
  vim.wo[self.talk.view.win].statusline = (" %%#HellionHeading#%d/%d %s%%#HellionDim#%s%%<%%= %s ×%.2g · n/p scene · space again · t preset · +/- speed · q quit ")
    :format(self.at, #G.scenes, G.scenes[self.at].name, ended and " ■" or "", G.PRESETS[self.preset], require("engine").motion.speed)
end
function M:play(at)
  self.at = (at - 1) % #G.scenes + 1
  self.talk:fresh({ model = MODEL })
  local p = setmetatable({ gallery = self, items = {}, n = 0 }, P)
  self.run = coroutine.create(function() G.scenes[self.at].play(p) end)
  p.run = self.run
  self:line()
  self:resume(self.run)
end
function M:tune(preset, speed)
  self.preset = (preset - 1) % #G.PRESETS + 1
  motion.setup(G.PRESETS[self.preset])
  if speed then require("engine").motion.speed = math.max(0.1, math.min(4, speed)) end
  self:line()
end

function G.start()
  local g = setmetatable({ at = 1, preset = 1 }, M)
  vim.o.laststatus = 2
  local function speed(by) return function() g:tune(g.preset, require("engine").motion.speed * by) g:play(g.at) end end
  local DO = { ["scene on"] = function() g:play(g.at + 1) end, ["scene back"] = function() g:play(g.at - 1) end, again = function() g:play(g.at) end,
    preset = function() g:tune(g.preset + 1) g:play(g.at) end, faster = speed(1.25), slower = speed(0.8), quit = function() vim.cmd("qa!") end }
  g.talk = require("hellion.ui.window").new({ label = "claude", model = MODEL, cwd = "/gallery", on = function(what) if DO[what] then return DO[what]() end end,
    keys = { n = "scene on", p = "scene back", ["<Space>"] = "again", t = "preset", ["+"] = "faster", ["="] = "faster", ["-"] = "slower", q = "quit" } })
  g:tune(1)
  g:play(1)
  return g
end
return G

-- The lists one picks from, out of a session's facts: model, mode and other options, settings, usage. Plain data in, plain data out.
-- Each is a panel (see ui/panel.lua) whose items carry `act`, done by app.lua: { "set", option, value }, { "open", list, option }, { "sessions" } (the launcher), { "new" },
-- { "account", folder or false for the usual one }. s: the session's facts, and accounts (see provider.lua) where there are any.
-- nil and a word: why there is nothing to show.
local reading = require("hellion.reading")
local P = {}

local function find(s, what)
  for _, o in ipairs(s.options or {}) do if o.what == what or o.id == what then return o end end
end
local function effort(s) return find(s, "thought_level") or find(s, "effort") end
local function named(c) return tostring(c.name or c.value) end
local function value(o)
  for _, c in ipairs(o.choices or {}) do if c.value == o.value then return named(c) end end
  return tostring(o.value)
end

function P.option(s, what)
  local o = what == "effort" and effort(s) or find(s, what)
  if not o or #(o.choices or {}) == 0 then return nil, "The agent offers no choice of " .. what end
  local p = { title = o.name or o.id, items = {}, sel = 1 }
  for i, c in ipairs(o.choices) do
    local now = c.value == o.value
    if now then p.sel = i end
    p.items[i] = { label = named(c), desc = c.about, current = now, act = { "set", o.id, c.value } }
  end
  return p
end
function P.mode(s) return P.option(s, "mode") end

-- the model, and below the list its effort
function P.model(s)
  local p, no = P.option(s, "model")
  local o = p and effort(s)
  if not o or #(o.choices or {}) == 0 then return p, no end
  p.side, p.extra = "effort", { { "  Effort:  ", "HellionDim" } }
  for i, c in ipairs(o.choices) do
    if i > 1 then p.extra[#p.extra + 1] = { " · ", "HellionRule" } end
    local now = c.value == o.value
    p.extra[#p.extra + 1] = { now and "[" .. named(c) .. "]" or named(c), now and "HellionHeading" or "HellionDim" }
  end
  return p
end
-- what ← and → do there
function P.beside(s, by)
  local o = effort(s)
  for i, c in ipairs(o and o.choices or {}) do
    if c.value == o.value then
      local to = o.choices[i + by]
      return to and { "set", o.id, to.value }
    end
  end
  return o and o.choices[1] and { "set", o.id, o.choices[1].value }
end

function P.account(s)
  if #(s.accounts or {}) == 0 then return nil, "The agent has no accounts to choose from" end
  local p = { title = ("Account (%s)"):format(s.provider), items = {}, sel = 1 }
  for i, a in ipairs(s.accounts) do
    if a.current then p.sel = i end
    p.items[i] = { label = a.name, desc = a.about, current = a.current, act = { "account", a.folder or false } }
  end
  return p
end

function P.settings(s)
  local items, seen = {}, {}
  local function add(label, desc, ...) items[#items + 1] = { label = label, desc = desc, act = { ... } } end
  local function option(o, list)
    if not o or seen[o.id] or #(o.choices or {}) == 0 then return end
    seen[o.id] = true
    add(o.name or o.id, value(o), "open", list or "option", not list and o.id or nil)
  end
  option(find(s, "model"), "model") option(effort(s)) option(find(s, "mode"), "mode") option(find(s, "fast"))
  for _, o in ipairs(s.options or {}) do option(o) end
  if s.limits then add("Usage", "plan limits", "open", "usage") end
  for _, a in ipairs(s.accounts or {}) do if a.current then add("Account", a.label, "open", "account") end end
  if s.prefs then
    add("Live thoughts", s.prefs.thought_live and "expanded" or "collapsed", "pref", "thought_live")
    add("Thought bar", s.prefs.thought_bottom and "bottom (fade)" or "top", "pref", "thought_bottom")
    add("Animations", s.prefs.preset, "pref", "preset")
    add("Stream reveal", s.prefs.reveal, "pref", "reveal")
  end
  add("Sessions", "switch to another", "sessions")
  return { title = "Settings", items = items, sel = 1 }
end

function P.usage(s, _, now)
  local items = {}
  for _, pool in ipairs(s.limits or {}) do
    for _, m in ipairs(pool.meters or {}) do
      local at = reading.iso(m.resetsAt)
      items[#items + 1] = { label = (pool.poolId ~= "plan" and pool.label and pool.label .. " · " or "") .. (m.label or m.meterId or "?"), used = m.usedPercent,
        desc = (m.usedPercent and ("%d%% used"):format(math.floor(m.usedPercent + 0.5)) or m.status or pool.state or "")
          .. (at and " · resets " .. os.date(at - now < 86400 and "%H:%M" or "%a %H:%M", at) or "") }
    end
  end
  if #items == 0 then return nil, "The agent has not reported usage yet" end
  return { title = "Usage", items = items, usage = true }
end

-- a message that is for Hellion and not for the agent: what to do, or nil. no: why it can't be done
local LISTS = { usage = "usage", config = "settings", settings = "settings", resume = "sessions", sessions = "sessions" }
local OPTIONS = { model = "model", effort = "effort", mode = "mode", fast = "fast" }
local ANEW = { clear = true, reset = true, new = true }
-- name, what it does, what it takes, its other names, whether there is such a thing now (nil: always)
local OWN = {
  { "model", "Model and effort", "[name]", {}, function(s) return find(s, "model") end },
  { "effort", "Effort", "[level]", {}, effort },
  { "mode", "Permission mode", "[name]", {}, function(s) return find(s, "mode") end },
  { "fast", "Fast mode", "[on|off]", {}, function(s) return find(s, "fast") end },
  { "account", "Account the agent runs on", "[name]", {}, function(s) return #(s.accounts or {}) > 0 end },
  { "usage", "Usage of the plan", nil, {}, function(s) return s.limits end },
  { "settings", "Settings of the session", nil, { "config" } },
  { "sessions", "All sessions", nil, { "resume" } },
  { "clear", "New session in the same folder", nil, { "new", "reset" } },
}
-- all one can type after "/": Hellion's own, then the agent's. { name, desc, hint, also }, see ui/draft.lua
function P.commands(s)
  local out, ours = {}, {}
  local function put(name, desc, hint, also) ours[name] = true out[#out + 1] = { name = name, desc = desc, hint = hint, also = also } end
  for _, c in ipairs(OWN) do
    if not c[5] or c[5](s) then
      put(c[1], c[2], c[3])
      for _, n in ipairs(c[4]) do put(n, c[2], c[3], true) end
    end
  end
  for _, c in ipairs(s.commands or {}) do if not ours[c.name] then put(c.name, c.about or "", c.takes) end end
  return out
end

-- the account meant by a word: its name, a part of what is said of it, or "next"
local function account(s, arg)
  local low = arg:lower()
  for i, a in ipairs(s.accounts) do if a.current and (low == "next" or low == "toggle" or low == "switch" or low == "-") then return s.accounts[i % #s.accounts + 1] end end
  for _, a in ipairs(s.accounts) do if a.name:lower() == low then return a end end
  for _, a in ipairs(s.accounts) do if (a.name .. " " .. a.about):lower():find(low, 1, true) then return a end end
end
function P.command(s, text)
  local name, arg = text:match("^/([%w_%-]+)%s*(.-)%s*$")
  name = name and name:lower()
  if not name or text:find("\n") then return nil end
  if LISTS[name] and (arg == "" or LISTS[name] ~= "sessions") then return LISTS[name] == "sessions" and { "sessions" } or { "open", LISTS[name] } end
  if ANEW[name] and arg == "" then
    if s.state == "working" or s.state == "waiting" then return nil, ("/%s: not while the agent is working"):format(name) end
    return { "new" }
  end
  if name == "account" and #(s.accounts or {}) > 0 then
    if arg == "" then return { "open", "account" } end
    local a = account(s, arg)
    if not a then return nil, "No such account: " .. arg end
    return { "account", a.folder or false }
  end
  local what = OPTIONS[name]
  local o = what and (what == "effort" and effort(s) or find(s, what))
  if not o then return nil end
  if arg == "" then return { "open", (what == "model" or what == "mode") and what or "option", what } end
  arg = arg:lower()
  for _, same in ipairs({ function(v) return v == arg end, function(v) return v:find(arg, 1, true) ~= nil end }) do
    for _, c in ipairs(o.choices or {}) do
      if same(tostring(c.value):lower()) or same(named(c):lower()) then return { "set", o.id, c.value } end
    end
  end
end

-- feature runtime (see app.lua) ----------------------------------------------------------

local provider, motion = require("hellion.provider"), require("hellion.ui.motion")
local I = {}
I.__index = I

P.name = "picks"
P.keys = { ["<leader>am"] = "model", ["<leader>aM"] = "mode", ["<leader>ad"] = "settings" }
P.says = { model = "Model", mode = "Permission mode", settings = "Settings" }

function P.new() return setmetatable({}, I) end
function I:switch() self.shown = nil end
function I:slash_commands(app) return P.commands(app:known()) end

function I:command(app, text)
  local act, why = P.command(app:known(), text)
  if why then vim.notify(why, vim.log.levels.WARN) return "stop" end
  if act then vim.schedule(function() self:run(app, act) end) return "done" end
end

function I:open(app, name, what, sel)
  local p, no = P[name](app:known(), what, os.time())
  if not p then return vim.notify(no) end
  if sel then p.sel = math.max(1, math.min(sel, #p.items)) end
  app:each("before_panel")
  p.pick = function(i) self:run(app, p.items[i].act, name, i) end
  p.step = p.side and function(by) local act = P.beside(app.things:get("session") or {}, by) if act then self:run(app, act) end end
  p.closed = function() if self.shown and self.shown.panel == p then self.shown = nil end end
  self.shown = { panel = p, name = name, what = what }
  app.screen:panel(p)
end

function I:draw(app)
  local shown = self.shown
  if not shown then return end
  local was, p = shown.panel, P[shown.name](app:known(), shown.what, os.time())
  if not p then app.screen:panel(nil) return end
  if vim.deep_equal(p.extra, was.extra) and vim.deep_equal(p.items, was.items) then return end
  app.screen:repanel({ items = p.items, extra = p.extra, side = p.side, sel = math.max(1, math.min(was.sel or 1, #p.items)) })
end

function I:run(app, act, from_panel, from_sel)
  local what, x, y = unpack(act)
  if what == "set" then app:ask("session.set", { option = x, value = y })
  elseif what == "open" then self:open(app, x, y)
  elseif what == "sessions" then app:sessions()
  elseif what == "account" then self:account(app, x or nil)
  elseif what == "pref" then
    if x == "thought_live" then app.prefs.thought_live = not app.prefs.thought_live
    elseif x == "thought_bottom" then app.prefs.thought_bottom = not app.prefs.thought_bottom
    elseif x == "preset" then motion.cycle_preset()
    elseif x == "reveal" then motion.cycle_reveal() end
    app:draw("at once")
    if from_panel == "settings" then self:open(app, "settings", nil, from_sel) end
  elseif what == "new" then
    local s = app.things:get("session") or {}
    app:switch({ provider = s.provider, folder = s.folder, agent_env = provider.env(s.provider, provider.folder(s.provider, s.env)) })
  end
end

function I:account(app, folder)
  local s, id = app.things:get("session") or {}, app.id
  if (provider.folder(s.provider, s.env) or "") == (folder or "") then return vim.notify("This account is already in use") end
  if s.state == "working" or s.state == "waiting" then return vim.notify("The account changes only between turns", vim.log.levels.WARN) end
  app:ask("session.close", {}, function(_, no)
    if no then return vim.notify(no, vim.log.levels.WARN) end
    app.link:ask("session.open", { session = id, env = provider.env(s.provider, folder) })
  end)
end

I.actions = {}
for _, name in ipairs({ "model", "mode", "settings" }) do
  I.actions[name] = function(self, app) self:open(app, name) end
end

return P

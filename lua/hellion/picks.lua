-- The lists one picks from, out of a session's facts: model, mode and other options, settings, usage. Plain data in, plain data out.
-- Each is a panel (see ui/panel.lua) whose items carry `act`, done by app.lua: { "set", option, value }, { "open", list, option }, { "sessions" } (the launcher), { "new" }.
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
function P.command(s, text)
  local name, arg = text:match("^/([%w_%-]+)%s*(.-)%s*$")
  name = name and name:lower()
  if not name or text:find("\n") then return nil end
  if LISTS[name] and (arg == "" or LISTS[name] ~= "sessions") then return LISTS[name] == "sessions" and { "sessions" } or { "open", LISTS[name] } end
  if ANEW[name] and arg == "" then
    if s.state == "working" or s.state == "waiting" then return nil, ("/%s: not while the agent is working"):format(name) end
    return { "new" }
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

return P

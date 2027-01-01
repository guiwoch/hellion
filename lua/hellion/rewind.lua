-- Going back to before a message: what is offered, and what each choice would do. Plain data in, plain data out.
local M = {}

-- plan: the daemon's answer to "rewind.plan"; items: the conversation's; id: the message's.
-- Returns what one picks from: { { label, act = { talk =, files =, edit = } or nil to leave it }, … }, and notes about it: { { text, warn = true }, … }
function M.choices(plan, items, id)
  local from, turns, calls = nil, 0, 0
  for _, it in ipairs(items) do
    if it.id == id then from = it end
    if from and it.kind == "user" and not it.own then turns = turns + 1 elseif from and it.kind == "tool" then calls = calls + 1 end
  end
  local flist = type(plan.files) == "table" and plan.files or {}
  local code = false -- (files only said to be lost don't count)
  for _, f in ipairs(flist) do code = code or f["do"] ~= "skip" end
  local out, notes = {}, {}
  local function offer(label, act) out[#out + 1] = { label = label, act = act } end
  local function note(text, warn) notes[#notes + 1] = { text, warn = warn or nil } end

  if plan.how == "none" then
    if code then offer("Restore code and edit message", { files = true, edit = true }) end
    offer("Edit message", { edit = true })
    local why = type(plan.why) == "string" and plan.why or "the agent can't go back to this message"
    note("conversation: kept (" .. why .. "); the message is copied to the message box")
  else
    if code then offer("Restore code and conversation", { talk = true, files = true }) end
    offer("Restore conversation", { talk = true })
    local parts = { turns > 1 and turns .. " turns" or "this turn" }
    if calls > 0 then parts[2] = calls .. (calls == 1 and " tool call" or " tool calls") end
    note(("drops conversation%s (%s)"):format(from and (from.ts or "") ~= "" and " from " .. from.ts or "", table.concat(parts, ", ")), turns > 1)
    if plan.how == "anew" then note("conversation: first message, the agent starts a new session") end
  end
  if code then offer("Restore code", { files = true }) end
  offer("Never mind")

  if #flist > 0 then
    note("code put back:")
    for _, f in ipairs(flist) do
      local what = f["do"]
      local why = type(f.why) == "string" and f.why or "unknown"
      local yours = f.yours == true
      note((what == "delete" and "    − " or what == "skip" and "    ✗ " or "    ↺ ") .. tostring(f.path or "") .. (what == "delete" and "  (made since, deleted)" or "")
        .. (what == "skip" and "  (cannot be put back: " .. why .. ")" or "") .. (yours and "  (later edits by others are lost too)" or ""), yours or what == "skip")
    end
  else note("code: no code changed since") end
  if plan.unseen == true then note("code: changes made before this session was opened here are not known", true) end
  return out, notes
end

-- what was done to files, in words. r: { restored, removed, not }. Returns the words, and whether something failed
function M.done(r)
  r = type(r) == "table" and r or {}
  local function files(n) return n .. (n == 1 and " file" or " files") end
  local t = {}
  local restored, removed = tonumber(r.restored) or 0, tonumber(r.removed) or 0
  if restored > 0 then t[#t + 1] = files(restored) .. " restored" end
  if removed > 0 then t[#t + 1] = files(removed) .. " deleted" end
  local lost = type(r["not"]) == "table" and r["not"] or {}
  if #lost > 0 then t[#t + 1] = "not restored: " .. table.concat(lost, ", ") end
  return #t > 0 and table.concat(t, ", ") or nil, #lost > 0
end

-- feature runtime (see app.lua) ----------------------------------------------------------

local reading = require("hellion.reading")
local R = {}
R.__index = R

M.name = "rewind"
M.keys = { x = "rewind" }
M.says = { rewind = "Rewind to before this message" }

function M.new() return setmetatable({}, R) end

function R:blocks_draft() return self.going_back == true end
function R:switch() self.panel, self.going_back = nil, false end
function R:before_send(app) if self.panel then app.screen:panel(nil) end end
function R:draw(app, s)
  if self.panel and s.state ~= "idle" and not self.going_back then app.screen:panel(nil) end
end

-- to before a message: first what it would do, then what one picks
function R:start(app, it)
  if self.panel then return app.screen:panel(nil) end
  if app.screen.talk.state.view then return vim.notify("Rewind: only available in the conversation itself") end
  if not it or it.kind ~= "user" then return vim.notify("Rewind: no message under the cursor") end
  if it.own then return vim.notify("Rewind: this command was not sent to the agent") end
  if (app.things:get("session") or {}).state ~= "idle" then return vim.notify("Rewind: not available while the agent is working") end
  local p = { into = it.id, items = {}, sel = 1, label = "rewind · finding… · x cancel · ", stays = true }
  p.closed = function() if self.panel == p then self.panel = nil end end
  p.pick = function(i)
    local act = p.items[i].act
    if not act then return app.screen:panel(nil) end
    self:go_back(app, it.id, act, p)
  end
  app.screen:panel(p)
  self.panel = p
  app:ask("rewind.plan", { entry = it.id }, function(plan, no)
    if self.panel ~= p then return end
    if no then app.screen:panel(nil) return vim.notify("Rewind: " .. no, vim.log.levels.WARN) end
    local items, notes = M.choices(plan, app.reading:items(), it.id)
    app.screen:repanel({ items = items, notes = notes, label = "rewind to before this · <CR> pick · x cancel · " })
  end)
end

function R:go_back(app, entry, act, p)
  if self.going_back then return end
  local id, parts = app.id, (app.things:get(entry) or {}).parts
  local function over(r, no)
    self.going_back = false
    if app.id ~= id then return end
    if self.panel == p then app.screen:panel(nil) end
    if no then return vim.notify("Rewind failed: " .. no, vim.log.levels.WARN) end
    local said, lost = M.done(r and r.files or { restored = 0, removed = 0 })
    if said then vim.notify("Rewind: " .. said, lost and vim.log.levels.WARN or vim.log.levels.INFO) end
    if not (act.talk or act.edit) then return end
    app.screen:to_end()
    app.screen.box:before(reading.draft({ parts = parts or {} }))
    app.screen.box:focus()
  end
  self.going_back = true
  if not (act.talk or act.files) then return over() end
  app.screen:repanel({ items = {}, notes = {}, label = "rewind · in progress · " })
  app:ask("rewind.do", { entry = entry, conversation = act.talk or nil, files = act.files or nil }, over)
end

R.actions = { rewind = function(self, app, it) return self:start(app, it) end }

return M

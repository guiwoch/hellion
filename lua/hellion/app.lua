-- One session in this nvim: the daemon's news in, what one wants out. Draws nothing and decides nothing itself:
-- link and things bring it, reading gives it meaning, ui/screen shows it.
local link, things, reading = require("hellion.daemon.link"), require("hellion.daemon.things"), require("hellion.reading")
local speed, provider, config = require("hellion.speed"), require("hellion.provider"), require("hellion.config")
local events, title, look, motion = require("hellion.events"), require("hellion.title"), require("hellion.ui.look"), require("hellion.ui.motion")
local FEATURES = {
  require("hellion.picks"),
  require("hellion.rewind"),
  require("hellion.beside"),
  require("hellion.reply"),
}
local A = {}
A.__index = A

local function merged(base, field)
  local out = vim.tbl_extend("force", {}, base)
  for _, mod in ipairs(FEATURES) do if mod[field] then out = vim.tbl_extend("force", out, mod[field]) end end
  return out
end

-- opts: what to open: provider, folder (a new session), and agent_session, title (one the agent has already), or session (one the daemon has);
-- agent_env, when it is to run otherwise than usual (see provider.lua); daemon (its command), env (the daemon's), root (Hellion's folder)
function A.open(opts)
  local a = setmetatable({ opts = opts, things = things.new(), speed = speed.new(), id = opts.session, folder = opts.folder or vim.fn.getcwd(),
    features = {}, prefs = { thought_live = false, thought_bottom = true } }, A)
  a.reading = reading.new(a.things)
  a.screen = require("hellion.ui.screen").new({ label = opts.provider, cwd = a.folder, clip = require("hellion.clipboard"),
    max_width = config.values.max_width, keys = merged(A.keys, "keys"), vkeys = merged({}, "vkeys"), says = merged(A.says, "says"),
    commands = function() return a.commands or {} end,
    speed = function() return a.speed:text(vim.uv.now(), true) end,
    on = function(what, ...) return a:on(what, ...) end })
  for _, mod in ipairs(FEATURES) do
    local inst = mod.new and mod.new(a) or mod
    a.features[#a.features + 1] = inst
    if mod.name then a[mod.name] = inst end
  end
  a.on_cfg = function(v)
    if a.closed then return end
    look.highlights()
    a.screen.talk.view:set_max_width(v.max_width)
    a.screen.talk.doc:wake()
    a:draw("at once")
  end
  config.on_change(a.on_cfg)
  a.save_gen = 0
  a.link = link.new({ command = opts.daemon, env = opts.env, news = function(x) a:news(x) end, up = function() a:up() end,
    lost = function() a.woken = false end,
    down = function(why) a.screen:show({ status = { state = "error", error = why } }) end })
  return a
end

function A:each(hook, ...)
  for _, f in ipairs(self.features) do if f[hook] then f[hook](f, self, ...) end end
end
function A:any(hook, ...)
  for _, f in ipairs(self.features) do
    if f[hook] then local v = f[hook](f, self, ...) if v then return v end end
  end
end

-- connected, or again so: everything, or what was missed
function A:up()
  if self.id and not self.found then return self:find() end
  if self.id then return self:join() end
  if self.beginning then return end
  self.beginning = true
  local o, name = self.opts, self.opts.provider
  self.link:ask("session.new", { provider = name, folder = self.folder, agent_session = o.agent_session, title = o.title, env = o.agent_env or provider.env(name, provider.account(name)) }, function(x, no)
    self.beginning = false
    if no then return self.screen:show({ status = { state = "error", error = no } }) end
    self.id, self.found = x.session, true
    self:join()
  end)
end
-- the session whose id begins so
function A:find()
  self.link:ask("join", {}, function(x, no)
    local ids = {}
    for _, s in ipairs(x and x.sessions or {}) do if vim.startswith(s.session, self.id) then ids[#ids + 1] = s.session end end
    if #ids ~= 1 then no = no or (#ids == 0 and "No session begins with " or "Several sessions begin with ") .. self.id end
    if no then return self.screen:show({ status = { state = "error", error = no } }) end
    self.id, self.found = ids[1], true
    self:join()
  end)
end
function A:join()
  local id = self.id
  self.link:ask("join", { session = id, from = self.things.n > 0 and self.things.n or nil, epoch = self.things.epoch }, function(x, no)
    if id ~= self.id then return end
    if no then return self.screen:show({ status = { state = "error", error = no } }) end
    local first = self.things.n == 0
    if first and not A._warned_daemon then
      local want = require("hellion.version"):match("^%d+%.%d+%.%d+")
      local got = type(x.daemon_version) == "string" and x.daemon_version or nil
      if want and got ~= want then
        A._warned_daemon = true
        vim.notify(("Running helliond is v%s; client is v%s. Restart helliond when convenient."):format(got or "<0.3.0", want), vim.log.levels.WARN)
      end
    end
    self.things:joined(x)
    self:draw(first and "at once" or nil)
    if first then self.screen:to_end() end
    local s = self.things:get("session") or {}
    if first and s.draft and self.screen.box:empty() then self.screen.box:restore(reading.draft(s.draft)) end
    if self.woken then return end
    self.woken = true
    local env = self.opts.agent_env
    local function open() self.link:ask("session.open", { session = id, env = env }) end
    if s.state == "off" then open()
    elseif env and provider.folder(s.provider, s.env) ~= provider.folder(s.provider, vim.tbl_map(function(v) return v ~= vim.NIL and v or nil end, env)) then -- (running as somebody else)
      if s.state == "working" or s.state == "waiting" then return vim.notify("The account changes only between turns", vim.log.levels.WARN) end
      self.link:ask("session.close", { session = id }, function(_, why) if why then return vim.notify(why, vim.log.levels.WARN) end open() end)
    end
  end)
end

function A:news(x)
  local prev = self.things:get("session")
  local prev_since = prev and prev.since
  if x.list or x.session ~= self.id or not self.things:take(x) then return end
  local set = x.id == "session" and x.set
  if set and (set.tokens == vim.NIL or (set.since and set.since ~= vim.NIL and set.since ~= prev_since)) then self.speed = speed.new() end
  if set and set.tokens and set.tokens ~= vim.NIL then self.speed:counted(set.tokens) end
  local st = (self.things:get("session") or {}).state
  local came = x.grow == "text" and x.text or x.set and x.thing == "entry" and (x.set.kind == "text" or x.set.kind == "thought") and x.set.text
  if came and st == "working" then self.speed:wrote(#came, vim.uv.now()) end
  if set and type(set.draft) == "table" and set.draft.parts and not self:any("blocks_draft") and self.screen.box:empty() then self.screen.box:restore(reading.draft(set.draft)) end -- (given back: it never reached the agent)
  if self.due then return end
  self.due = true -- (all that came together is drawn once)
  vim.schedule(function() self.due = false self:draw() end)
end

function A:draw(act)
  local s = self.things:get("session") or {}
  local items = self.reading:items()
  title.set(s.title or "hellion")
  local sid, prov = s.agent_session or self.id, s.provider
  if prov and (sid ~= self.told_sid or prov ~= self.told_prov) then
    self.told_sid, self.told_prov = sid, prov
    events.emit("session", sid, prov)
  end
  local st, kind = "idle", nil
  if s.state == "working" then st = "working"
  elseif s.state == "waiting" then
    st = "blocked"
    for q in self.things:each("question") do if q.state == "waiting" then kind = q.permission and "permission" or "question" end end
  end
  if st ~= self.told_state or kind ~= self.told_kind then
    self.told_state, self.told_kind = st, kind
    events.emit("state", st, kind)
  end
  local commands = {}
  for _, f in ipairs(self.features) do
    if f.slash_commands then vim.list_extend(commands, f:slash_commands(self) or {}) end
  end
  if not vim.deep_equal(commands, self.commands) then self.commands = commands self.screen.box:recount() end
  local model = self.reading:model()
  local view = self:any("take_view", items)
  local live = s.state == "working" or s.state == "waiting"
  local now = vim.uv.now()
  local status = self.reading:status(items, self.speed:text(now, live))
  if s.state == "starting" then
    if not self.starting_at then
      local at = now
      self.starting_at = at
      vim.defer_fn(function()
        if not self.closed and self.starting_at == at and (self.things:get("session") or {}).state == "starting" then self:draw() end
      end, 150)
    end
    if now - self.starting_at < 150 then status = false end
  else
    self.starting_at = nil
  end
  self.screen:show({ items = view and self.reading:items(view.id) or items, view = view or false, label = s.provider, cwd = s.folder, model = model, working = view and not view.done or not view and live,
    most = config.values.max_output, thought_live = self.prefs.thought_live, thought_bottom = self.prefs.thought_bottom, status = status }, act)
  self.screen:facts(vim.tbl_extend("force", self.reading:facts(), { branch = self:branch(s.folder), account = s.provider and provider.who(s.provider, s.env) }))
  self:each("draw", s, items)
end
-- the session's facts, and the accounts its agent could run on
function A:known()
  local s = self.things:get("session") or {}
  return vim.tbl_extend("force", s, { accounts = s.provider and provider.accounts(s.provider, s.env),
    prefs = { thought_live = self.prefs.thought_live, thought_bottom = self.prefs.thought_bottom, preset = motion.preset, reveal = motion.reveal } })
end
function A:branch(folder)
  if folder and self.asked_branch ~= folder then
    self.asked_branch = folder
    vim.system({ "git", "-C", folder, "symbolic-ref", "--short", "HEAD" }, { text = true, env = { GIT_OPTIONAL_LOCKS = "0" } }, vim.schedule_wrap(function(r)
      if folder ~= self.asked_branch then return end
      self.its_branch = r.code == 0 and vim.trim(r.stdout) or nil
      self.screen:facts({ branch = self.its_branch })
    end))
  end
  return self.its_branch
end

-- what one does ---------------------------------------------------------------------

A.keys = { ["<leader>ai"] = "stop", ["<leader>ab"] = "background", ["<leader>al"] = "sessions", ["<leader>ap"] = "peek" }
A.says = { stop = "Interrupt the agent", background = "Send running work to the background", sessions = "Sessions", peek = "Open the images of this message" }

function A:ask(what, x, done) self.link:ask(what, vim.tbl_extend("force", { session = self.id }, x or {}), done) end

-- to another session in the same window. x: what to open, as in A.open. The one left goes on by itself.
function A:switch(x)
  if self.beginning then return end
  if x.session and x.session == self.id and not x.agent_env then return end
  self.save_gen = (self.save_gen or 0) + 1
  if self.id then
    self:save()
    self.link:ask("leave", { session = self.id }, function() end)
  end
  for _, k in ipairs({ "provider", "folder", "session", "agent_session", "title", "agent_env" }) do self.opts[k] = x[k] end
  self.folder = x.folder or self.folder
  self.id, self.found, self.woken = x.session, x.session ~= nil, false
  self.things, self.speed = things.new(), speed.new()
  self.reading = reading.new(self.things)
  self.asked_branch, self.its_branch, self.starting_at = nil, nil, nil
  self:each("switch")
  self.screen:fresh({ label = x.provider, cwd = self.folder })
  self:up()
end
-- the list of all there are, over this one
function A:sessions()
  local s = self.things:get("session") or {}
  require("hellion.launcher").open({ root = self.opts.root, folder = s.folder or self.folder, current = s.agent_session, daemon = self.opts.daemon, env = self.opts.env,
    on_open = function(x) self:switch(x) end, on_close = function() end })
end
function A:save()
  if self.id and self.things.n > 0 and not self.screen.box.asked then
    self:ask("draft.save", { draft = self.screen.box:empty() and vim.NIL or self.screen.box:draft() }, function() end)
  end
end

local DO = {}
function DO.send(a, message)
  if not a.id then return false end
  local own = message.text:match("^!%s*(.*)$")
  if own == "" then return false end
  local cmd = a:any("command", message.text)
  if cmd == "stop" then return false elseif cmd then return true end
  local id = a.id
  a:each("before_send")
  if not own then a:each("prepare_send", message) end
  a:ask(own and "shell.run" or "message.send", own and { command = own } or { parts = reading.parts(message) }, function(_, no)
    if no then
      vim.notify(no, vim.log.levels.WARN)
      if a.id == id and a.screen.box:empty() then a.screen.box:restore(message.draft) end -- (nothing one wrote is lost)
    end
  end)
  a.screen:to_end()
  return true
end
function DO.answer(a, it, picks)
  a:ask("question.answer", { question = it.question, answers = reading.answers(it, picks) }, function(_, no)
    a.screen:show({ sending = false })
    if no then vim.notify(no, vim.log.levels.WARN) end
  end)
end
function DO.stop(a) a:ask("turn.stop") end
function DO.background(a) a:ask("turn.background") end
function DO.sessions(a) a:sessions() end
function DO.peek(a, it) -- (in the system's viewer; from the box: its own)
  if a:any("peek", it) then return end
  local files = it and it.images or vim.api.nvim_get_current_win() == a.screen.box.win and vim.tbl_values(a.screen.box.images) or {}
  if #files == 0 then return vim.notify("No images here") end
  for _, f in ipairs(files) do
    local _, no = vim.ui.open(f)
    if no then vim.notify(no, vim.log.levels.WARN) end
  end
end
function DO.changed(a)
  if a.saving then return end
  a.saving = true
  local id, gen = a.id, a.save_gen
  vim.defer_fn(function()
    a.saving = false
    if a.id == id and a.save_gen == gen then a:save() end
  end, 500)
end

function A:on(what, ...)
  if DO[what] then return DO[what](self, ...) end
  if what == "enter" then
    local it, e = ...
    if it and it.images and e and e.mark and e.mark.imgs then
      for _, r in ipairs(e.mark.imgs) do
        if e.col >= r[1] and e.col < r[2] and it.images[r[3]] then
          local _, no = vim.ui.open(it.images[r[3]])
          if no then vim.notify(no, vim.log.levels.WARN) end
          return true
        end
      end
    end
    return self:any("enter", ...) == true
  end
  for _, f in ipairs(self.features) do
    local fn = f.actions and f.actions[what]
    if fn then return fn(f, self, ...) end
  end
end
function A:close()
  self.closed = true
  if self.on_cfg then config.off_change(self.on_cfg) self.on_cfg = nil end
  self.save_gen = (self.save_gen or 0) + 1
  self:save()
  self:each("close")
  self.link:close() self.screen:close()
end

return A

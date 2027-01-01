-- One session in this nvim: the daemon's news in, what one wants out. Draws nothing and decides nothing itself:
-- link and things bring it, reading gives it meaning, ui/screen shows it.
local link, things, reading = require("hellion.daemon.link"), require("hellion.daemon.things"), require("hellion.reading")
local speed, picks, rewind, provider = require("hellion.speed"), require("hellion.picks"), require("hellion.rewind"), require("hellion.provider")
local A = {}
A.__index = A

-- opts: what to open: provider, folder (a new session), and agent_session, title (one the agent has already), or session (one the daemon has);
-- agent_env, when it is to run otherwise than usual (see provider.lua); daemon (its command), env (the daemon's), root (Hellion's folder)
function A.open(opts)
  local a = setmetatable({ opts = opts, things = things.new(), speed = speed.new(), id = opts.session, folder = opts.folder or vim.fn.getcwd() }, A)
  a.reading = reading.new(a.things)
  a.screen = require("hellion.ui.screen").new({ label = opts.provider, cwd = a.folder, clip = require("hellion.clipboard"), keys = A.keys, says = A.says,
    commands = function() return a.commands or {} end, on = function(what, ...) return a:on(what, ...) end })
  a.beside = require("hellion.beside").new(a)
  a.link = link.new({ command = opts.daemon, env = opts.env, news = function(x) a:news(x) end, up = function() a:up() end,
    down = function(why) a.screen:show({ status = { state = "error", error = why } }) end })
  return a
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
  self.link:ask("join", { session = id, from = self.things.n > 0 and self.things.n or nil }, function(x, no)
    if id ~= self.id then return end
    if no then return self.screen:show({ status = { state = "error", error = no } }) end
    local first = self.things.n == 0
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
  if x.list or x.session ~= self.id or not self.things:take(x) then return end
  local set = x.id == "session" and x.set
  if set and set.tokens == vim.NIL then self.speed = speed.new() elseif set and set.tokens then self.speed:counted(set.tokens) end
  local st = (self.things:get("session") or {}).state
  local came = x.grow == "text" and x.text or x.set and x.thing == "entry" and (x.set.kind == "text" or x.set.kind == "thought") and x.set.text
  if came and st == "working" then self.speed:wrote(#came, vim.uv.now()) end
  if set and type(set.draft) == "table" and set.draft.parts and not self.going_back and self.screen.box:empty() then self.screen.box:restore(reading.draft(set.draft)) end -- (given back: it never reached the agent)
  if self.due then return end
  self.due = true -- (all that came together is drawn once)
  vim.schedule(function() self.due = false self:draw() end)
end

function A:draw(act)
  local s = self.things:get("session") or {}
  local items = self.reading:items()
  vim.o.titlestring = (s.title or "hellion"):gsub("%s+", " "):gsub("%%", "%%%%")
  local commands = picks.commands(self:known())
  if not vim.deep_equal(commands, self.commands) then self.commands = commands self.screen.box:recount() end
  local model = self.reading:model()
  local was, view = self.beside.id, self.beside:view()
  if was and not view then self.screen:look(nil, items) end -- (it is gone)
  self.screen:show({ items = view and self.reading:items(view.id) or items, view = view or false, label = s.provider, cwd = s.folder, model = model, working = view and not view.done or not view and s.state == "working",
    status = self.reading:status(items, self.speed:text(vim.uv.now())) }, act)
  self.screen:facts(vim.tbl_extend("force", self.reading:facts(), { branch = self:branch(s.folder), account = s.provider and provider.who(s.provider, s.env) }))
  if self.back and s.state ~= "idle" and not self.going_back then self.screen:panel(nil) end
  self:relist()
  self.beside:show()
end
-- the session's facts, and the accounts its agent could run on
function A:known()
  local s = self.things:get("session") or {}
  return vim.tbl_extend("force", s, { accounts = s.provider and provider.accounts(s.provider, s.env) })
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

A.keys = { ["<leader>ai"] = "stop", ["<leader>ab"] = "background", ["<leader>am"] = "model", ["<leader>aM"] = "mode", ["<leader>ad"] = "settings", ["<leader>al"] = "sessions", x = "rewind", ["<leader>at"] = "tasks", ["<leader>ap"] = "peek" }
A.says = { stop = "Interrupt the agent", background = "Send running work to the background", model = "Model", mode = "Permission mode", settings = "Settings", sessions = "Sessions", rewind = "Rewind to before this message", tasks = "What runs beside the conversation", peek = "Open the images of this message" }

function A:ask(what, x, done) self.link:ask(what, vim.tbl_extend("force", { session = self.id }, x or {}), done) end

-- a list to pick from, at the conversation's end (see picks.lua)
function A:list(name, what)
  local p, no = picks[name](self:known(), what, os.time())
  if not p then return vim.notify(no) end
  self.beside:look(nil)
  p.pick = function(i) self:act(p.items[i].act) end
  p.step = p.side and function(by) local act = picks.beside(self.things:get("session") or {}, by) if act then self:act(act) end end
  p.closed = function() if self.shown and self.shown.panel == p then self.shown = nil end end
  self.shown = { panel = p, name = name, what = what }
  self.screen:panel(p)
end
-- the facts behind an open list changed
function A:relist()
  local shown = self.shown
  if not shown then return end
  local was, p = shown.panel, picks[shown.name](self:known(), shown.what, os.time())
  if not p or (vim.deep_equal(p.extra, was.extra) and vim.deep_equal(p.items, was.items)) then return end
  self.screen:repanel({ items = p.items, extra = p.extra, side = p.side, sel = math.min(was.sel or 1, #p.items) })
end
function A:act(act)
  local what, x, y = unpack(act)
  if what == "set" then self:ask("session.set", { option = x, value = y })
  elseif what == "open" then self:list(x, y)
  elseif what == "sessions" then self:sessions()
  elseif what == "account" then self:account(x or nil)
  elseif what == "new" then
    local s = self.things:get("session") or {}
    self:switch({ provider = s.provider, folder = s.folder, agent_env = provider.env(s.provider, provider.folder(s.provider, s.env)) })
  end
end

-- the same session as somebody else: its agent ends and begins again
function A:account(folder)
  local s, id = self.things:get("session") or {}, self.id
  if (provider.folder(s.provider, s.env) or "") == (folder or "") then return vim.notify("This account is already in use") end
  if s.state == "working" or s.state == "waiting" then return vim.notify("The account changes only between turns", vim.log.levels.WARN) end
  self:ask("session.close", {}, function(_, no)
    if no then return vim.notify(no, vim.log.levels.WARN) end
    self.link:ask("session.open", { session = id, env = provider.env(s.provider, folder) })
  end)
end

-- to before a message: first what it would do, then what one picks (see rewind.lua)
function A:rewind(it)
  if self.back then return self.screen:panel(nil) end
  if self.beside.id then return vim.notify("Rewind: only available in the conversation itself") end
  if not it or it.kind ~= "user" then return vim.notify("Rewind: no message under the cursor") end
  if it.own then return vim.notify("Rewind: this command was not sent to the agent") end
  if (self.things:get("session") or {}).state ~= "idle" then return vim.notify("Rewind: not available while the agent is working") end
  local p = { into = it.id, items = {}, sel = 1, label = "rewind · finding… · x cancel · ", stays = true }
  p.closed = function() if self.back == p then self.back = nil end end
  p.pick = function(i)
    local act = p.items[i].act
    if not act then return self.screen:panel(nil) end
    self:go_back(it.id, act, p)
  end
  self.screen:panel(p)
  self.back = p
  self:ask("rewind.plan", { entry = it.id }, function(plan, no)
    if self.back ~= p then return end
    if no then self.screen:panel(nil) return vim.notify("Rewind: " .. no, vim.log.levels.WARN) end
    local items, notes = rewind.choices(plan, self.reading:items(), it.id)
    self.screen:repanel({ items = items, notes = notes, label = "rewind to before this · <CR> pick · x cancel · " })
  end)
end
function A:go_back(entry, act, p)
  if self.going_back then return end
  local id, parts = self.id, (self.things:get(entry) or {}).parts
  local function over(r, no)
    self.going_back = false
    if self.id ~= id then return end
    if self.back == p then self.screen:panel(nil) end
    if no then return vim.notify("Rewind failed: " .. no, vim.log.levels.WARN) end
    local said, lost = rewind.done(r and r.files or { restored = 0, removed = 0 })
    if said then vim.notify("Rewind: " .. said, lost and vim.log.levels.WARN or vim.log.levels.INFO) end
    if not (act.talk or act.edit) then return end
    self.screen:to_end()
    self.screen.box:before(reading.draft({ parts = parts or {} }))
    self.screen.box:focus()
  end
  self.going_back = true
  if not (act.talk or act.files) then return over() end
  self.screen:repanel({ items = {}, notes = {}, label = "rewind · in progress · " })
  self:ask("rewind.do", { entry = entry, conversation = act.talk or nil, files = act.files or nil }, over)
end

-- to another session in the same window. x: what to open, as in A.open. The one left goes on by itself.
function A:switch(x)
  if self.beginning then return end
  if x.session and x.session == self.id and not x.agent_env then return end
  if self.id then
    self:save()
    self.link:ask("leave", { session = self.id }, function() end)
  end
  for _, k in ipairs({ "provider", "folder", "session", "agent_session", "title", "agent_env" }) do self.opts[k] = x[k] end
  self.folder = x.folder or self.folder
  self.id, self.found, self.woken = x.session, x.session ~= nil, false
  self.things, self.speed = things.new(), speed.new()
  self.reading = reading.new(self.things)
  self.asked_branch, self.its_branch, self.going_back = nil, nil, false
  self.beside:leave()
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
  local act, why = picks.command(a:known(), message.text)
  if why then vim.notify(why, vim.log.levels.WARN) return false end
  if act then vim.schedule(function() a:act(act) end) return true end -- (once the box is empty and left)
  local id = a.id
  if a.back then a.screen:panel(nil) end
  a.beside:look(nil)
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
function DO.rewind(a, it) a:rewind(it) end
function DO.peek(a, it) -- (in the system's viewer; from the box: its own)
  local files = it and it.images or vim.api.nvim_get_current_win() == a.screen.box.win and vim.tbl_values(a.screen.box.images) or {}
  if #files == 0 then return vim.notify("No images here") end
  for _, f in ipairs(files) do
    local _, no = vim.ui.open(f)
    if no then vim.notify(no, vim.log.levels.WARN) end
  end
end
function DO.tasks(a) a.beside:toggle() end
function DO.list(a) if not a.beside.id then return false end a.beside:list() end -- ("-" in a task)
function DO.open(a, it) a.beside:look(it.agent or it.shell) end
for _, name in ipairs({ "model", "mode", "settings" }) do DO[name] = function(a) a:list(name) end end
function DO.changed(a)
  if a.saving then return end
  a.saving = true
  vim.defer_fn(function()
    a.saving = false
    a:save()
  end, 500)
end

function A:on(what, ...) if DO[what] then return DO[what](self, ...) end end
function A:close() self.beside:close() self.link:close() self.screen:close() end

return A

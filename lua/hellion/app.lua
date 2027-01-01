-- One session in this nvim: the daemon's news in, what one wants out. Draws nothing and decides nothing itself:
-- link and things bring it, reading gives it meaning, ui/screen shows it.
local link, things, reading = require("hellion.daemon.link"), require("hellion.daemon.things"), require("hellion.reading")
local speed = require("hellion.speed")
local A = {}
A.__index = A

-- opts: provider, folder (a new session) or session (an old one); daemon (its command), env
function A.open(opts)
  local a = setmetatable({ opts = opts, things = things.new(), speed = speed.new(), id = opts.session, folder = opts.folder or vim.fn.getcwd() }, A)
  a.reading = reading.new(a.things)
  a.screen = require("hellion.ui.screen").new({ label = opts.provider, cwd = a.folder, clip = require("hellion.clipboard"), keys = A.keys, says = A.says,
    commands = function() return a.commands or {} end, on = function(what, ...) return a:on(what, ...) end })
  a.link = link.new({ command = opts.daemon, env = opts.env, news = function(x) a:news(x) end, up = function() a:up() end,
    down = function(why) a.screen:show({ status = { state = "error", error = why } }) end })
  return a
end

-- connected, or again so: everything, or what was missed
function A:up()
  if self.id and not self.found then return self:find() end
  if self.id then return self:join() end
  self.link:ask("session.new", { provider = self.opts.provider, folder = self.folder }, function(x, no)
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
  self.link:ask("join", { session = self.id, from = self.things.n > 0 and self.things.n or nil }, function(x, no)
    if no then return self.screen:show({ status = { state = "error", error = no } }) end
    local first = self.things.n == 0
    self.things:joined(x)
    self:draw(first and "at once" or nil)
    if first then self.screen:to_end() end
    local s = self.things:get("session") or {}
    if first and s.draft and self.screen.box:empty() then self.screen.box:restore(s.draft) end
    if s.state == "off" and not self.woken then
      self.woken = true
      self.link:ask("session.open", { session = self.id })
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
  if self.due then return end
  self.due = true -- (all that came together is drawn once)
  vim.schedule(function() self.due = false self:draw() end)
end

function A:draw(act)
  local s = self.things:get("session") or {}
  local items = self.reading:items()
  vim.o.titlestring = (s.title or "hellion"):gsub("%s+", " "):gsub("%%", "%%%%")
  self.commands = vim.tbl_map(function(c) return { name = c.name, desc = c.about or "", hint = c.takes } end, s.commands or {})
  local model = self.reading:model()
  self.screen:show({ items = items, label = s.provider, cwd = s.folder, model = model, working = s.state == "working",
    status = self.reading:status(items, self.speed:text(vim.uv.now())) }, act)
  self.screen:facts(vim.tbl_extend("force", self.reading:facts(), { branch = self:branch(s.folder) }))
end
function A:branch(folder)
  if folder and self.asked_branch ~= folder then
    self.asked_branch = folder
    vim.system({ "git", "-C", folder, "symbolic-ref", "--short", "HEAD" }, { text = true, env = { GIT_OPTIONAL_LOCKS = "0" } }, vim.schedule_wrap(function(r)
      self.its_branch = r.code == 0 and vim.trim(r.stdout) or nil
      self.screen:facts({ branch = self.its_branch })
    end))
  end
  return self.its_branch
end

-- what one does ---------------------------------------------------------------------

A.keys = { ["<leader>ai"] = "stop", ["<leader>ab"] = "background", ["<leader>am"] = "model", ["<leader>aM"] = "mode", ["<leader>ad"] = "options" }
A.says = { stop = "Interrupt the agent", background = "Let what runs go on in the background", model = "Model", mode = "Permission mode", options = "All options of this agent" }

function A:ask(what, x, done) self.link:ask(what, vim.tbl_extend("force", { session = self.id }, x or {}), done) end
function A:choose(o)
  vim.ui.select(o.choices, { prompt = o.name or o.id, format_item = function(c) return (c.value == o.value and "● " or "○ ") .. tostring(c.name or c.value) .. (c.about and "  " .. c.about or "") end }, function(c)
    if c then self:ask("session.set", { option = o.id, value = c.value }) end
  end)
end

local DO = {}
function DO.send(a, message)
  if not a.id then return false end
  a:ask("message.send", { parts = reading.parts(message) }, function(_, no)
    if no then
      vim.notify(no, vim.log.levels.WARN)
      if a.screen.box:empty() then a.screen.box:restore(message.draft) end -- (nothing one wrote is lost)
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
for _, what in ipairs({ "model", "mode" }) do
  DO[what] = function(a)
    local _, o = reading.option(a.things:get("session") or {}, what)
    if o then a:choose(o) else vim.notify("This agent has no " .. what .. " to choose") end
  end
end
function DO.options(a)
  vim.ui.select((a.things:get("session") or {}).options or {}, { prompt = "Options", format_item = function(o) return o.name or o.id end }, function(o) if o then a:choose(o) end end)
end
function DO.changed(a)
  if a.saving then return end
  a.saving = true
  vim.defer_fn(function()
    a.saving = false
    if a.id and not a.screen.box.asked then a:ask("draft.save", { draft = a.screen.box:empty() and vim.NIL or a.screen.box:draft() }, function() end) end
  end, 500)
end

function A:on(what, ...) if DO[what] then return DO[what](self, ...) end end
function A:close() self.link:close() self.screen:close() end

return A

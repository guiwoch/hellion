-- What runs beside a session's conversation, for app.lua: the list of it at the right, and one of it in the conversation's place.
local side = require("hellion.ui.side")
local B = {}
B.__index = B
local MOST = 3000 -- lines of a shell's output

function B.new(app)
  local b = setmetatable({ app = app }, B)
  b.side = side.new(function(what, id) b:on(what, id) end)
  return b
end

function B:find(id) for _, t in ipairs(self.app.reading:tasks()) do if t.id == id then return t end end end
-- the one looked at, as it is now; nil: the conversation itself is in the window
function B:view()
  local t = self.id and self:find(self.id)
  if not t then self.id = nil return nil end
  if t.kind == "shell" then
    local ok, lines = pcall(vim.fn.readfile, t.file or "", "", -MOST)
    t.body = ok and table.concat(lines, "\n"):gsub("%s+$", "") or ""
  end
  return t
end

-- id nil: back to the conversation, where one was in it
function B:look(id)
  if id and not self:find(id) then return vim.notify("Nothing is known of this task", vim.log.levels.WARN) end
  if id == self.id then return end
  self.id = id
  self.app.screen:look(self:view(), id and self.app.reading:items(id) or self.app.reading:items())
  self:show()
end
function B:toggle() if self.side:is_open() then self.side:close() else self:list() end end
function B:list() self:show() self.side:open(self.app.screen.win) end
function B:leave() self.id = nil self:show() end

-- something is otherwise than it was
function B:show()
  local tasks, running = self.app.reading:tasks(), self.id ~= nil
  for _, t in ipairs(tasks) do running = running or not t.done end
  self.side:show({ state = (self.app.things:get("session") or {}).state, tasks = tasks, shown = self.id, now = os.time() })
  if (self.side:is_open() or self.id) and running then self:tick() end
end
-- once a second while there is something to see of it
function B:tick()
  if self.waits then return end
  self.waits = true
  vim.defer_fn(function()
    self.waits = false
    if self.closed then return end
    if self.id then self.app:draw() else self:show() end
  end, 1000)
end

function B:stop(t, done)
  self.app:ask("task.stop", { task = t.id }, function(_, no) vim.notify(no and ("Not stopped: %s (%s)"):format(t.title, no) or "Stopped: " .. t.title, no and vim.log.levels.WARN or nil) end)
end
function B:on(what, id)
  if what == "look" then
    vim.api.nvim_set_current_win(self.app.screen.win)
    return self:look(id)
  end
  local n = 0
  for _, t in ipairs(self.app.reading:tasks()) do
    if what == "stop" and t.id == id then return t.done and vim.notify("This task has ended already") or not t.done and self:stop(t) end
    if what == "stop all" and t.kind == "agent" and not t.done then n = n + 1 self:stop(t) end
  end
  if n == 0 then vim.notify("No agent is running") end
end
function B:close() self.closed = true self.side:close() end

return B

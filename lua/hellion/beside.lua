-- What runs beside a session's conversation, for app.lua: the list of it at the right, and one of it in the conversation's place.
local side, tasks_ui = require("hellion.ui.side"), require("hellion.ui.tasks")
local B = {
  name = "beside",
  keys = { ["<leader>at"] = "tasks", ["-"] = "list" },
  says = { tasks = "What runs beside the conversation", list = "From a task: the list of them" },
}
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
  local tasks, now, active = self.app.reading:tasks(), os.time(), false
  local side_open = self.side:is_open()
  for _, t in ipairs(tasks) do
    if not t.done then active = true
    elseif side_open and t.ended and now - t.ended < tasks_ui.LINGER then active = true end
  end
  self.side:show({ state = (self.app.things:get("session") or {}).state, tasks = tasks, shown = self.id, now = now })
  if (side_open or (self.id and active)) and active then self:tick() end
end
-- once a second while there is something to see of it
function B:tick()
  if self.waits then return end
  self.waits = true
  vim.defer_fn(function()
    self.waits = false
    if self.closed or not vim.api.nvim_win_is_valid(self.app.screen.win) then return end
    local viewed = self.id and self:find(self.id)
    if viewed and not viewed.done then self.app:draw() else self:show() end
  end, 1000)
end

function B:stop(t, done)
  self.app:ask("task.stop", { task = t.id }, function(_, no) vim.notify(no and ("Not stopped: %s (%s)"):format(t.title, no) or "Stopped: " .. t.title, no and vim.log.levels.WARN or nil) end)
end
function B:on(what, id)
  if what == "look" then
    if not vim.api.nvim_win_is_valid(self.app.screen.win) then return end
    vim.api.nvim_set_current_win(self.app.screen.win)
    return self:look(id)
  end
  if what == "stop" then
    local t = self:find(id)
    if not t then vim.notify("Nothing is known of this task", vim.log.levels.WARN)
    elseif t.done then vim.notify("This task has ended already")
    else self:stop(t) end
    return
  end
  local n = 0
  for _, t in ipairs(self.app.reading:tasks()) do
    if what == "stop all" and t.kind == "agent" and not t.done then n = n + 1 self:stop(t) end
  end
  if n == 0 then vim.notify("No agent is running") end
end
function B:close() self.closed = true self.side:close() end
function B:draw() self:show() end
function B:before_send() self:look(nil) end
function B:before_panel() self:look(nil) end
function B:switch() self:leave() end
function B:take_view(app, items)
  local was, view = self.id, self:view()
  if was and not view then app.screen:look(nil, items) end -- (it is gone)
  return view
end
function B:enter(_, it)
  if it and (it.agent or it.shell) then self:look(it.agent or it.shell) return true end
end
B.actions = {
  tasks = function(self) self:toggle() end,
  list = function(self) if not self.id then return false end self:list() end,
}

return B

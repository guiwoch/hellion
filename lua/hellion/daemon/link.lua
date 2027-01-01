-- The line to the daemon: requests out, news in. Starts one if there is none, and comes back by itself after a break.
local uv = vim.uv
local L = {}
L.__index = L

function L.home()
  local function var(k) local v = vim.env[k] return v ~= "" and v or nil end
  return var("HELLION_HOME") or var("XDG_STATE_HOME") and vim.env.XDG_STATE_HOME .. "/hellion" or vim.env.HOME .. "/.local/state/hellion"
end

-- opts: command (the daemon's), env; news(message); up(), each time it is connected; down(why), when it can't be reached at all
function L.new(opts)
  local l = setmetatable({ opts = opts, next = 0, waiting = {}, queue = {}, rest = "", tries = 0 }, L)
  l:connect()
  return l
end

function L:connect()
  if self.closed then return end
  local pipe = assert(uv.new_pipe(false))
  pipe:connect(L.home() .. "/socket", function(err)
    vim.schedule(function()
      if self.closed then return pipe:close() end
      if err then
        pipe:close()
        return self:again(err)
      end
      self.pipe, self.tries, self.rest = pipe, 0, ""
      pipe:read_start(vim.schedule_wrap(function(e, data)
        if self.pipe ~= pipe then return end
        if e or not data then return self:lost() end
        self:read(data)
      end))
      local queue = self.queue
      self.queue = {}
      if self.opts.up then self.opts.up() end
      for _, m in ipairs(queue) do self:write(m) end
    end)
  end)
end
function L:again(err)
  self.tries = self.tries + 1
  if self.tries == 1 then
    local cmd = self.opts.command or { "helliond" }
    local ok, why = pcall(vim.system, cmd, { detach = true, env = self.opts.env })
    if not ok then return self:give_up(tostring(why)) end
  elseif self.tries > 220 then return self:give_up("no daemon: " .. err) end
  vim.defer_fn(function() self:connect() end, self.tries <= 100 and 30 or 100)
end
function L:give_up(why)
  for _, cb in pairs(self.waiting) do cb(nil, why) end
  self.waiting, self.queue = {}, {}
  if self.opts.down then self.opts.down(why) end
end
function L:lost()
  if self.pipe and not self.pipe:is_closing() then self.pipe:close() end
  self.pipe = nil
  local waiting = self.waiting
  self.waiting = {}
  for _, cb in pairs(waiting) do cb(nil, "the daemon went away") end
  if self.opts.lost then self.opts.lost() end
  self:connect()
end

function L:read(data)
  local from = 1
  data = self.rest .. data
  while true do
    local e = data:find("\n", from, true)
    if not e then break end
    local ok, m = pcall(vim.json.decode, data:sub(from, e - 1))
    from = e + 1
    if ok then
      if type(m.no) == "string" and m.no:find("^there is no action") then m.no = "The running daemon is an older version without this function. Restart required: helliond do daemon.stop" end
      local cb = m.re and self.waiting[m.re]
      if cb then self.waiting[m.re] = nil cb(m.ok, m.no)
      elseif not m.re then self.opts.news(m) end
    end
  end
  self.rest = data:sub(from)
end

function L:write(m)
  if self.pipe and not self.pipe:is_closing() then
    local pipe = self.pipe
    local ok = pcall(pipe.write, pipe, vim.json.encode(m) .. "\n", function(err)
      if err then vim.schedule(function() if self.pipe == pipe then self:lost() end end) end
    end)
    if not ok then self.queue[#self.queue + 1] = m self:lost() end
  else self.queue[#self.queue + 1] = m end
end
-- what: an action of the daemon's schema. done(answer, why not)
function L:ask(what, x, done)
  self.next = self.next + 1
  self.waiting[self.next] = done or function(_, no) if no then vim.notify(no, vim.log.levels.WARN) end end
  self:write(vim.tbl_extend("force", x or {}, { id = self.next, ["do"] = what }))
end
function L:close()
  self.closed = true
  if self.pipe and not self.pipe:is_closing() then self.pipe:close() end
end
return L

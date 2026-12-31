-- The way in. A doc is a content and its views.
--
--   local doc = require("engine").new()
--   doc:apply({ { set = "a", kind = "markdown", text = "Hello" } })
--   local view = doc:view({ win = 0, follow = true, on = function(e) … end, keys = { ["<CR>"] = "open" } })
--   doc:apply({ { append = "a", text = ", world" } })
local content, motion, report = require("engine.content"), require("engine.motion"), require("engine.report")
local E = { TICK = 16, BUDGET = 4 }
local D = {}
D.__index = D
E.blocks, E.motion = require("engine.blocks"), motion

local all = setmetatable({}, { __mode = "k" }) -- docs with views
local due, timer, last = {}, nil, 0
local group = vim.api.nvim_create_augroup("engine", {})
local function ms() return vim.uv.hrtime() / 1e6 end

local run
local function ask(after)
  if timer then return end
  timer = vim.defer_fn(function() timer = nil run() end, after)
end
-- one scheduler for all docs: the first change at once, then a frame per tick at most
function run()
  last = ms()
  local docs, quiet, moving = due, false, false
  due = {}
  for doc in pairs(docs) do
    local ok, q, m = xpcall(doc.frame, debug.traceback, doc, last)
    if not ok then vim.schedule(function() error(q, 0) end)
    elseif q or m then due[doc] = true quiet, moving = quiet or q, moving or m end
  end
  if next(due) then ask((quiet and not moving) and 4 or math.max(1, E.TICK - (ms() - last))) end
end

function E.new()
  return setmetatable({ content = content.new(), views = {}, queue = {}, now = ms() }, D)
end

function D:wake()
  due[self] = true
  if not self.manual then ask(math.max(0, math.ceil(E.TICK - (ms() - last)))) end
end

function D:apply(changes)
  for _, c in ipairs(changes) do self.queue[#self.queue + 1] = c end
  self:wake()
end

function D:view(opts)
  require("engine.theme").setup()
  local v = require("engine.view").new(self, opts or {})
  self.views[#self.views + 1] = v
  all[self] = true
  local function keys(n)
    for lhs in pairs(n.data.keys or {}) do v:map(lhs) end
    for _, k in ipairs(n.kids) do keys(k) end
  end
  keys(self.content.root)
  self:wake()
  return v
end

function D:text(id) local n = self.content.nodes[id] return n and content.text(n) end

-- One frame. now: ms. Returns: is quiet work left, is anything moving.
function D:frame(now)
  local t = ms()
  for i = #self.views, 1, -1 do
    if not self.views[i]:alive() then table.remove(self.views, i):close() end
  end
  local dt = math.min(100, now - self.now)
  self.now = now
  local c, q = self.content, self.queue
  self.queue = {}
  for _, v in ipairs(self.views) do v:hold() end
  local refused = c:apply(q)
  for _, x in ipairs(q) do
    if x.keys then for _, v in ipairs(self.views) do for lhs in pairs(x.keys) do v:map(lhs) end end end
  end
  c:release(function(n, text)
    local pace = motion.paces[n.data.pace]
    return pace and #self.views > 0 and pace(text, math.max(1, dt)) or #text
  end)
  local quiet, moving, rows = false, next(c.waiting) ~= nil, 0
  for _, v in ipairs(self.views) do
    local f, more, moves = v:frame(now, E.BUDGET * 1e6)
    v.last_frame = f
    for _, s in ipairs(f.splices) do rows = rows + #s[3] end
    quiet, moving = quiet or more, moving or moves
  end
  report("engine", "frame", { changes = #q, rows = rows, ms = math.floor((ms() - t) * 100) / 100, quiet = quiet, moving = moving })
  for _, r in ipairs(refused) do
    report("engine", "refused", { change = r.change, why = r.why })
    self.refused = self.refused or {}
    if #self.refused < 100 then table.insert(self.refused, r) end
  end
  return quiet, moving
end

vim.api.nvim_create_autocmd("WinResized", { group = group, callback = function()
  for _, win in ipairs(vim.v.event.windows or {}) do
    local v = E.at(win)
    if v then v.doc:wake() end
  end
end })
vim.api.nvim_create_autocmd("ColorScheme", { group = group, callback = function() require("engine.theme").setup() end })

-- the view in a window
function E.at(win)
  if win == 0 or not win then win = vim.api.nvim_get_current_win() end
  for doc in pairs(all) do for _, v in ipairs(doc.views) do if v.win == win then return v end end end
end

return E

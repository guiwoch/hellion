-- The way in. A doc is a content and its views.
--
--   local doc = require("engine").new()
--   doc:apply({ { set = "a", kind = "markdown", text = "Hello" } })
--   local view = doc:view({ win = 0, follow = true, on = function(e) … end, keys = { ["<CR>"] = "open" } })
--   doc:apply({ { append = "a", text = ", world" } })
local content, motion, scheduler, report = require("engine.content"), require("engine.motion"), require("engine.scheduler"), require("engine.report")
local view, theme = require("engine.view"), require("engine.theme")
local E = { BUDGET = 4, blocks = require("engine.blocks"), motion = motion } -- (BUDGET: ms of layout in a frame)
local D = {}
D.__index = D
local all = setmetatable({}, { __mode = "k" }) -- docs with views
local group = vim.api.nvim_create_augroup("engine", {})

function E.new()
  return setmetatable({ content = content.new(), views = {}, queue = {}, now = scheduler.now() }, D)
end

function D:wake() if not self.manual then scheduler.wake(self) end end

function D:apply(changes)
  for _, c in ipairs(changes) do self.queue[#self.queue + 1] = c end
  self:wake()
end

function D:view(opts)
  theme.setup()
  local v = view.new(self.content, opts or {})
  for _, n in pairs(self.content.nodes) do v.input:learn(n.data.keys) end
  self.views[#self.views + 1] = v
  all[self] = true
  self:wake()
  return v
end

-- the view looks there with the next frame; see view.lua
function D:reveal(v, id, at) v:aim(id, at) self:wake() end
function D:to_end(v) v:aim(nil, "end") self:wake() end

function D:text(id) local n = self.content.nodes[id] return n and content.text(n) end

-- One frame. now: ms. Returns: is quiet work left, is anything moving.
function D:frame(now)
  local t = scheduler.now()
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
    if x.keys then for _, v in ipairs(self.views) do v.input:learn(x.keys) end end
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
  report("engine", "frame", { changes = #q, rows = rows, ms = math.floor((scheduler.now() - t) * 100) / 100, quiet = quiet, moving = moving })
  for _, r in ipairs(refused) do
    report("engine", "refused", { change = r.change, why = r.why })
    self.refused = self.refused or {}
    if #self.refused < 100 then table.insert(self.refused, r) end
  end
  return quiet, moving
end

vim.api.nvim_create_autocmd("WinResized", { group = group, callback = function()
  for _, win in ipairs(vim.v.event.windows or {}) do
    local _, doc = E.at(win)
    if doc then doc:wake() end
  end
end })
vim.api.nvim_create_autocmd("ColorScheme", { group = group, callback = theme.setup })

-- the view in a window, and its doc
function E.at(win)
  if win == 0 or not win then win = vim.api.nvim_get_current_win() end
  for doc in pairs(all) do for _, v in ipairs(doc.views) do if v.win == win then return v, doc end end end
end

return E

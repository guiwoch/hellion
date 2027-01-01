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
  return setmetatable({ content = content.new(), views = {}, queue = {}, paced = setmetatable({}, { __mode = "k" }), now = scheduler.now() }, D)
end

function D:wake() if not self.manual then scheduler.wake(self) end end

-- how: in what way rows that come and go do so (a name from motion.moves, or { rows = name, change = name }; see README),
-- for all changes that don't say it themselves
function D:apply(changes, how)
  for _, c in ipairs(changes) do
    if how and c.how == nil then c = vim.tbl_extend("force", c, { how = how }) end
    self.queue[#self.queue + 1] = c
  end
  self:wake()
end

function D:view(opts)
  theme.setup()
  local v = view.new(self.content, opts or {})
  for _, n in pairs(self.content.nodes) do v.input:learn(n.data.keys) end
  self.views[#self.views + 1] = v
  v.painter.on_beside = function() self:wake() end
  all[self] = true
  self:wake()
  return v
end

-- the view looks there with the next frame; see view.lua
function D:reveal(v, id, at) v:aim(id, at) self:wake() end
function D:to_end(v) v:aim(nil, "end") self:wake() end

-- the cursor to a node's first row, with the next frame that has it; the window follows only if it must
-- (row: another one of its rows; whole: and the node's end is in sight, if all of it has room)
function D:go(v, id, row, whole) v.goal = { id = id, at = "cursor", i = row or 1, col = 0, whole = whole } self:wake() end
-- where the cursor is: the node, and what its kind says of that row (marks, see blocks.lua)
function D:at(v) local n, i = v:here() return n and n.id, n and (v.flow:laid(n).marks or {})[i] end
-- The cursor to the next or former (by 1 or -1) node with this `stop`; to the next level out, or in again (see view.lua)
function D:step(v, by, stop) local found = v:step(by, stop) self:wake() return found end
function D:out(v) return v:out() end
function D:back(v) local shut = v:back() self:wake() return shut end

function D:text(id) local n = self.content.nodes[id] return n and content.text(n) end

-- One frame. now: ms. Returns: is quiet work left; when something moves, in how many ms it wants the next one.
function D:frame(now)
  local t = scheduler.now()
  for i = #self.views, 1, -1 do
    if not self.views[i]:alive() then table.remove(self.views, i):close() end
  end
  local dt = math.min(100, now - self.now)
  self.now = now
  local c, q = self.content, self.queue
  self.queue = {}
  for _, v in ipairs(self.views) do v:hold(now) end
  local refused = c:apply(q)
  local bad = {}
  for _, r in ipairs(refused) do bad[r.change] = true end
  for _, x in ipairs(q) do
    if not bad[x] and type(x.keys) == "table" then for _, v in ipairs(self.views) do v.input:learn(x.keys) end end
  end
  c:release(function(n, text)
    local pace = motion.paces[n.data.pace]
    if not pace or n.hidden or #self.views == 0 or not motion.on then return #text end
    local p = self.paced[n] or { at = now - dt, grew = now, size = 0 }
    self.paced[n] = p
    if #text > p.size then p.grew = now end
    local k = pace(text, math.max(1, math.min(100, now - p.at)), { live = n.data.live, still = now - p.grew })
    if k > 0 then p.at = now end
    p.size = #text - k
    return k
  end)
  local quiet, moving, rows = false, next(c.waiting) and 0 or nil, 0
  for _, v in ipairs(self.views) do
    local f, more, moves = v:frame(now, E.BUDGET * 1e6)
    v.last_frame = f
    for _, s in ipairs(f.splices) do rows = rows + #s[3] end
    quiet, moving = quiet or more, moves and math.min(moves, moving or moves) or moving
  end
  report("engine", "frame", { changes = #q, rows = rows, ms = math.floor((scheduler.now() - t) * 100) / 100, quiet = quiet, moving = moving ~= nil })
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
vim.api.nvim_create_autocmd("WinClosed", { group = group, callback = function(e)
  local win = tonumber(e.match)
  if not win then return end
  for doc in pairs(all) do
    for i = #doc.views, 1, -1 do
      if doc.views[i].win == win then table.remove(doc.views, i):close() end
    end
  end
end })
vim.api.nvim_create_autocmd("ColorScheme", { group = group, callback = function() theme.setup(true) end })

-- the view in a window, and its doc
function E.at(win)
  if win == 0 or not win then win = vim.api.nvim_get_current_win() end
  for doc in pairs(all) do for _, v in ipairs(doc.views) do if v.win == win then return v, doc end end end
end

return E

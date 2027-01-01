-- A conversation in a window: holds what is seen of it, and its keys. What is said and done comes from outside (w:show),
-- what one wants of the agent goes outside (opts.on).
local engine = require("engine")
local talk, sync, passing = require("hellion.ui.conversation"), require("hellion.ui.sync"), require("hellion.ui.passing")
local status = require("hellion.ui.status")
local acts, ask, look = require("hellion.ui.acts"), require("hellion.ui.ask"), require("hellion.ui.look")
local W = {}
W.__index = W

local KEYS = { ["<CR>"] = "enter", za = "toggle", h = "out", l = "back", zm = "work", zr = "work_open", zM = "turns", zR = "open", zX = "reset",
  ["]]"] = "next message", ["[["] = "last message", ["]t"] = "next call", ["[t"] = "last call", gy = "copy", ["<Esc>"] = "close" }

local SAYS = { enter = "Open or close this; choose", toggle = "Open or close this", out = "Out, to what this is in", back = "Back in", work = "Close all work", work_open = "Open all work", turns = "Close all turns",
  open = "Open everything", reset = "As it was at first", ["next message"] = "Next message of yours", ["last message"] = "Message of yours before", ["next call"] = "Next call", ["last call"] = "Call before",
  copy = "Copy what is under the cursor", close = "Close the list", write = "Write to the agent" }

-- opts: win, items, label, model, cwd, working, and more of what conversation.lua describes;
-- on(what, …): "answer" (item, picks), "write" (item, question), "open" (item: what an agent or a shell did), or a key's own action; keys: more keys; says: { action = what it does }
function W.new(opts)
  look.highlights()
  local w = setmetatable({ on = opts.on or function() end, speed = opts.speed, nodes = {} }, W)
  w.state = { items = opts.items or {}, open = {}, closed = {}, quotes = {}, picks = {}, label = opts.label, model = opts.model, cwd = opts.cwd, working = opts.working }
  w.doc = engine.new()
  w.view = w.doc:view({ win = opts.win, follow = true, free = opts.free or 0.25, max_width = opts.max_width, keys = vim.tbl_extend("force", KEYS, opts.keys or {}), vkeys = opts.vkeys, says = vim.tbl_extend("force", SAYS, opts.says or {}), on = function(e) return w:press(e) end })
  w.group = vim.api.nvim_create_augroup("hellion.window" .. w.view.buf, {})
  vim.api.nvim_create_autocmd("CursorMoved", { group = w.group, buffer = w.view.buf, callback = function() w:over() end })
  vim.api.nvim_create_autocmd("BufWipeout", { group = w.group, buffer = w.view.buf, callback = function() w:close() end })
  w:show({ status = opts.status }, "at once")
  w.doc:to_end(w.view)
  return w
end

-- another conversation in the same window: nothing of the one before stays
function W:fresh(x)
  self:panel(nil)
  self.state.view, self.left = nil, nil
  for _, k in ipairs({ "open", "closed", "quotes", "picks" }) do self.state[k] = {} end
  self.state.sending, self.state.status, self.state.status_fade, self.state.model = nil, nil, nil, nil
  self:show(vim.tbl_extend("force", { items = {}, working = false }, x or {}), "at once")
end

-- a task in the conversation's place (view: see tasks.lua), or nil: the conversation again, as it was left
function W:look(view, items)
  local s = self.state
  if s.panel then self:panel(nil) end
  if view and not self.left then
    local n, i = self.view:here()
    self.left = { open = s.open, closed = s.closed, quotes = s.quotes, id = n and n.id, row = i, last = vim.api.nvim_win_get_cursor(self.view.win)[1] == vim.api.nvim_buf_line_count(self.view.buf) }
  end
  local left = self.left
  for _, k in ipairs({ "open", "closed", "quotes" }) do s[k] = not view and left and left[k] or {} end
  if not view then self.left = nil end
  s.view = view
  self:show({ items = items }, "at once")
  if view and view.kind == "shell" or not view and (not left or left.last) then self.doc:to_end(self.view)
  else self.doc:go(self.view, view and "view1" or left.id, not view and left.row or 1) end
end

-- act: "toggle" when somebody opened or closed something, "at once" when nothing is to move
function W:draw(act)
  local after = vim.deepcopy(talk.describe(self.state))
  local changes = sync(self.nodes, after)
  self.doc:apply(act == "at once" and changes or passing(changes, self.nodes, after, act))
  self.nodes = after
end

-- the time in the last row: only that row is described anew
function W:tick()
  local since = self.state.status and self.state.status.since
  if not since or self.state.now == os.time() then return end
  self.state.now = os.time()
  if self.speed then self.state.status.speed = self.speed() end
  if self.state.view then return self:draw() end
  local node = status.describe(self.state)
  self.doc:apply({ node })
  for i = #self.nodes, 1, -1 do if self.nodes[i].set == "status" then self.nodes[i] = vim.deepcopy(node) break end end
end
function W:stop_clock() if self.clock then self.clock:stop() self.clock:close() self.clock = nil end end
function W:close()
  self:stop_clock()
  if self.group then pcall(vim.api.nvim_del_augroup_by_id, self.group) self.group = nil end
end

-- the conversation went on. x: fields of the state that are others now (false: none any more)
function W:show(x, act)
  if x and x.status ~= nil then
    local prev = self.state.status and self.state.status.state
    local nxt = x.status and x.status.state
    if prev and nxt and prev ~= nxt then self.state.status_fade = { at = vim.uv.hrtime() / 1e6, done = nxt == "done" }
    elseif not nxt then self.state.status_fade = nil end
  end
  for k, v in pairs(x or {}) do self.state[k] = v end
  self.state.now = os.time()
  local st = self.state.status
  if st and st.since and not self.clock then
    self.clock = vim.uv.new_timer()
    self.clock:start(200, 200, vim.schedule_wrap(function() if self.clock then self:tick() end end))
  elseif not (st and st.since) then self:stop_clock() end
  self:draw(act)
end

function W:picked(it, picks, what, at)
  self.state.picks[it.id] = picks
  if what == "send" then self.state.sending = it.id end
  self:draw()
  if what == "send" then self.on("answer", it, picks)
  elseif what == "write" then self.on("write", it, at.q)
  elseif what == "missing" then vim.notify("Pick an answer to each question first") end
end
-- your own words for a question
function W:wrote(it, q, text) self:picked(it, ask.write(it, self.state.picks[it.id], q, text)) end

-- a list to pick from (see panel.lua), until something is picked or it is closed. nil: away with it
function W:panel(p)
  local was = self.state.panel
  self.state.panel = p
  self:draw()
  if was and was ~= p and was.closed then was.closed() end
  if p then
    vim.api.nvim_set_current_win(self.view.win)
    self:to_choice()
  elseif was and was.into and acts.find(self.state, was.into) then self.doc:go(self.view, was.into) end
end
-- the cursor on what is selected
function W:to_choice()
  local p = self.state.panel
  self.doc:go(self.view, p.into or "panel", p.items[1] and not p.usage and function(mark) return mark and mark.item == p.sel end or 1, true)
end
-- what it says changed while it is open. x: fields that are others now
function W:repanel(x)
  local p = self.state.panel
  local had = p.items[1]
  for k, v in pairs(x) do p[k] = v end
  self:draw("at once")
  if p.items[1] and not had then self:to_choice() end
end
-- the cursor is what selects
function W:over()
  local p = self.state.panel
  if not p or p.usage then return end
  local id, mark = self.doc:at(self.view)
  if id == (p.into or "panel") and mark and mark.item ~= p.sel then p.sel = mark.item self:draw("at once") end
end
function W:pick(i)
  local p = self.state.panel
  if not (p and p.items[i]) then return end
  if not p.stays then self:panel(nil) end
  p.pick(i)
end

function W:toggled(id) self:draw("toggle") if id then self.doc:go(self.view, id) end end

local DO = {}
DO["pick"] = function(self, e) if e.mark then self:pick(e.mark.item) end end
for i = 1, 9 do DO["pick " .. i] = function(self) self:pick(i) end end
for name, by in pairs({ ["side back"] = -1, ["side on"] = 1 }) do
  DO[name] = function(self) local p = self.state.panel if not (p and p.step) then return false end p.step(by) end
end
function DO.close(self)
  vim.cmd("nohlsearch")
  if not self.state.panel then return false end
  self:panel(nil)
end
function DO.toggle(self, e) self:toggled(acts.toggle(self.state, e.node, e.mark)) end
function DO.choose(self, e)
  local it = acts.find(self.state, e.node)
  local picks, what = ask.choose(it, self.state.picks[it.id], e.data.at)
  self:picked(it, picks, what, e.data.at)
end
function DO.enter(self, e)
  local it = acts.find(self.state, e.node)
  if self.on("enter", it, e) == true then return end
  DO.toggle(self, e)
end
function DO.out(self) return self.doc:out(self.view) end
function DO.back(self)
  local shut = self.doc:back(self.view)
  if not shut then return false end
  for _, id in ipairs(shut) do self.state.open[id] = true end
  if #shut > 0 then self:draw("toggle") end
end
for _, how in ipairs({ "work", "work_open", "turns", "open", "reset" }) do
  DO[how] = function(self, e) self:toggled(acts.fold_all(self.state, how, e.node)) end
end
for name, x in pairs({ ["next message"] = { 1, "message" }, ["last message"] = { -1, "message" }, ["next call"] = { 1, "call" }, ["last call"] = { -1, "call" } }) do
  DO[name] = function(self) for _ = 1, vim.v.count1 do self.doc:step(self.view, x[1], x[2]) end end
end
function DO.copy(self, e)
  local text, what = acts.text(self.state, e.node)
  if not text then return end
  vim.fn.setreg("+", text)
  vim.notify(("Copied %s (%d lines)"):format(what, #vim.split(text, "\n")))
end

function W:press(e)
  if DO[e.action] then return DO[e.action](self, e) end
  return self.on(e.action, acts.find(self.state, e.node), e)
end

return W

-- What one starts from, over whatever is open: a new session, or one there has been, of any agent. In a tab of its own.
-- launcher.open{ root, folder, current = the agent's id of the session now open, daemon, env, on_open(choice), on_close() }
--   choice: { session = the daemon's id, or provider, folder, agent_session, title; agent_env = only when an account was picked }
local engine, draw, sync = require("engine"), require("hellion.ui.launcher"), require("hellion.ui.sync")
local accounts, link, provider = require("hellion.accounts"), require("hellion.daemon.link"), require("hellion.provider")
local api, NIL = vim.api, { luanil = { object = true, array = true } }
local L = {}
L.__index = L

local KEYS = { ["<CR>"] = "enter", n = "new", A = "account", s = "pin", p = "park", r = "rename", ["/"] = "filter", H = "parked", R = "refresh", ["?"] = "help", ["<Esc>"] = "back" }
local SAYS = { enter = "Open / resume session", new = "New session", account = "Open on another account", pin = "Star / pin session", park = "Park / unpark session", rename = "Rename session", filter = "Filter sessions",
  parked = "Show / hide parked sessions", refresh = "Refresh sessions", help = "Show / hide keys", back = "Cancel / clear filter / back" }
for i = 1, 9 do KEYS[tostring(i)], SAYS["choice " .. i] = "choice " .. i, "Pick choice " .. i end

function L.open(opts)
  local folder = vim.fn.fnamemodify(opts.folder or vim.fn.getcwd(), ":p"):gsub("(.)/+$", "%1")
  local l = setmetatable({ opts = opts, nodes = {}, files = {}, agy = {}, ours = {}, folder = folder, laststatus = vim.o.laststatus, showtabline = vim.o.showtabline }, L)
  l.s = { sessions = {}, filter = "", parked = false, help = false, loading = true, here = { folder, vim.uv.fs_realpath(folder) }, home = vim.env.HOME, current = opts.current, live = {} }
  vim.cmd("tab split | enew")
  l.win, l.tab = api.nvim_get_current_win(), api.nvim_get_current_tabpage()
  l.doc = engine.new()
  l.view = l.doc:view({ win = l.win, keys = KEYS, says = SAYS, on = function(e) return l:press(e) end })
  vim.o.laststatus, vim.o.showtabline = 2, 0
  for k, v in pairs({ number = false, relativenumber = false, signcolumn = "no", foldcolumn = "0", statuscolumn = "", spell = false, cursorline = true, colorcolumn = "", fillchars = "stl:─,stlnc:─,eob: ",
    winhighlight = "StatusLine:HellionRule,StatusLineNC:HellionRule" }) do api.nvim_set_option_value(k, v, { win = l.win, scope = "local" }) end
  l.group = api.nvim_create_augroup("hellion.launcher" .. l.win, {})
  api.nvim_create_autocmd("CursorMoved", { group = l.group, buffer = l.view.buf, callback = function() l:over() end })
  api.nvim_create_autocmd({ "WinResized", "VimResized" }, { group = l.group, callback = function() l:draw() end })
  api.nvim_create_autocmd("WinClosed", { group = l.group, pattern = tostring(l.win), callback = function() l:close() end })
  l:draw("new")
  l.link = link.new({ command = opts.daemon, env = opts.env, news = function(x) l:news(x) end, up = function()
    l.link:ask("join", {}, function(x, no) if no then return end l.ours = {} for _, one in ipairs(x.sessions) do l.ours[one.session] = vim.deepcopy(one.set) end l:gather() end)
  end, down = function(why) vim.notify(why, vim.log.levels.ERROR) end })
  l:refresh()
  return l
end

-- at: the node the cursor is to go to
function L:draw(at)
  if self.closed or not api.nvim_win_is_valid(self.win) then return end
  self.s.now, self.s.width = os.time(), api.nvim_win_get_width(self.win)
  local on = at or self.doc:at(self.view)
  local after = draw.describe(self.s)
  self.doc:apply(sync(self.nodes, after))
  self.nodes = after
  for _, x in ipairs(after) do if x.set == on and not on:find("^section:") then self.doc:go(self.view, on) break end end
  vim.wo[self.win].statusline = draw.line(self.s)
end

-- what there is: the agents' own sessions, and what the daemon knows of them or has alone -----------------

local function run(l, what, done)
  vim.system({ "python3", l.opts.root .. "/sessions.py", what }, { text = true }, vim.schedule_wrap(function(r)
    if l.closed then return end
    local ok, x = pcall(vim.json.decode, r.stdout or "", NIL)
    done(r.code == 0 and ok and type(x) == "table" and x or nil)
  end))
end
function L:refresh()
  self.s.loading, self.s.more = true, vim.env.HELLION_NO_AGY ~= "1"
  self:draw()
  run(self, "list", function(x) self.s.loading = false self.files = x and x.sessions or {} self:gather() end)
  if self.s.more then run(self, "agy", function(x) self.s.more = false self.agy = x or {} self:gather() end) end
  if vim.env.HERDR_ENV == "1" and vim.fn.executable("herdr") == 1 then
    pcall(function() require("hellion.integrations.herdr").live_sessions(vim.schedule_wrap(function(live) self.elsewhere = live self:gather() end)) end)
  end
end
function L:news(x)
  if not x.list and not x.remove then return end
  if x.remove then self.ours[x.session] = nil
  else
    local o = self.ours[x.session] or {}
    self.ours[x.session] = o
    for k, v in pairs(x.set) do if v == vim.NIL then o[k] = nil else o[k] = v end end
  end
  self:gather()
end
function L.merge(files, agy, ours, elsewhere)
  local by, all, live = {}, {}, vim.tbl_extend("force", {}, elsewhere or {})
  local function put(x) by[x.provider .. ":" .. x.id] = x all[#all + 1] = x end
  for _, x in ipairs(files) do put(vim.deepcopy(x)) end
  for _, a in ipairs(agy) do
    local x = by["agy:" .. a.id]
    if not x then put(vim.deepcopy(a))
    else
      for _, k in ipairs({ "title", "cwd" }) do if (a[k] or "") ~= "" then x[k] = a[k] end end
      x.size, x.mtime = a.size, math.max(a.mtime or 0, x.mtime or 0)
    end
  end
  for id, o in pairs(ours) do
    local theirs = o.agent_session
    local x = theirs and by[o.provider .. ":" .. theirs]
    if not x and (o.title or (o.state and o.state ~= "off" and o.state ~= "failed")) then -- (one without a title and not running was never used)
      x = { provider = o.provider, id = theirs or id, title = o.title or "(untitled)", cwd = o.folder, mtime = math.floor((o.used or 0) / 1000) }
      put(x)
    end
    if x then
      x.session = id
      if o.state and o.state ~= "off" and o.state ~= "failed" then live[x.id] = { status = o.state, ours = true } end
    end
  end
  table.sort(all, function(a, b) if (a.mtime or 0) ~= (b.mtime or 0) then return (a.mtime or 0) > (b.mtime or 0) end return a.id < b.id end)
  return all, live
end
function L:gather()
  self.s.sessions, self.s.live = L.merge(self.files, self.agy, self.ours, self.elsewhere)
  self:draw()
end

-- what one does ------------------------------------------------------------------------------

function L:close(choice)
  if self.closed then return end
  self.closed = true
  api.nvim_del_augroup_by_id(self.group)
  self.link:close()
  local only = #api.nvim_list_tabpages() == 1
  if only then vim.cmd("tabnew") end
  if api.nvim_tabpage_is_valid(self.tab) then vim.cmd(api.nvim_tabpage_get_number(self.tab) .. "tabclose") end
  vim.o.laststatus, vim.o.showtabline = self.laststatus, self.showtabline
  if choice then self.opts.on_open(choice) elseif self.opts.on_close then self.opts.on_close() end
end

-- the session under the cursor
function L:here()
  local id = self.doc:at(self.view)
  for _, x in ipairs(self.s.sessions) do local k = draw.key(x) if id == k or id == k .. "/about" then return x, k end end
end
function L:prompt(p)
  p.sel = p.sel or 1
  self.s.prompt = p
  self:draw("choice:" .. p.sel)
end
function L:unprompt() local p = self.s.prompt self.s.prompt = nil self:draw(p and p.key) end
function L:over()
  local p, id = self.s.prompt, self.doc:at(self.view)
  local i = p and id and tonumber(id:match("^choice:(%d+)$"))
  if i and i ~= p.sel then p.sel = i self:draw() end
end
function L:accounts(name, key, title, pick)
  local p = { key = key, warning = title, warn_hl = "HellionDim", options = {} }
  for i, a in ipairs(accounts.list(name)) do
    if a.current then p.sel = i end
    p.options[i] = { label = ("%-10s %s%s"):format(a.name, accounts.describe(a), a.current and "  · current" or ""), fn = function() pick(a) end }
  end
  self:prompt(p)
end
function L:begin(name)
  local function go(a) self:close({ provider = name, folder = self.folder, agent_env = a and provider.env(name, a.config_dir) or nil }) end
  if #accounts.list(name) < 2 then return go() end
  self:accounts(name, "new", "Account (" .. name .. "):", go)
end
-- account: one picked for it, else as it was last
function L:resume(x, account)
  local live = self.s.live[x.id]
  local function go()
    self:close({ session = x.session, provider = x.provider, folder = x.cwd, agent_session = x.id, title = draw.name(x), agent_env = account and provider.env(x.provider, account.config_dir) })
  end
  if not live or live.ours or x.id == self.s.current then return go() end -- (one of the daemon's is simply joined)
  local p = { key = draw.key(x), warning = "This session is open " .. (live.where or "elsewhere") .. " (" .. (live.status or "live") .. "). Resuming here too may fork its history.", options = {} }
  if live.focus then p.options[1] = { label = "Focus it there", fn = function() self:unprompt() live.focus() end } end
  vim.list_extend(p.options, { { label = "Resume here anyway", fn = go }, { label = "Cancel", fn = function() self:unprompt() end } })
  self:prompt(p)
end
-- pins, parks and names are kept by sessions.py
function L:keep(x, ...)
  for _, f in ipairs(self.files) do if f.provider == x.provider and f.id == x.id then f.pinned, f.parked, f.alias = x.pinned, x.parked, x.alias end end
  local cmd = { "python3", self.opts.root .. "/sessions.py", "set", x.provider, x.id, ... }
  for flag, v in pairs({ ["--cwd"] = x.cwd, ["--title"] = x.title, ["--mtime"] = x.mtime and x.mtime > 0 and tostring(x.mtime) or nil }) do if v ~= "" then vim.list_extend(cmd, { flag, v }) end end
  vim.system(cmd, { text = true }, vim.schedule_wrap(function(r)
    if r.code ~= 0 then return vim.notify("Could not save session metadata: " .. (r.stderr or ""), vim.log.levels.WARN) end
    if not self.closed then run(self, "list", function(l) if l then self.files = l.sessions self:gather() end end) end
  end))
  self:draw()
end

local DO = {}
function DO.enter(l)
  local id = l.doc:at(l.view)
  local i = id and tonumber(id:match("^choice:(%d+)$"))
  if i then return l.s.prompt.options[i].fn() end
  if id == "new" then return DO.new(l) end
  local x = l:here()
  if x then l:resume(x) end
end
function DO.new(l)
  local p = { key = "new", options = {} }
  for i, x in ipairs(provider.LIST) do p.options[i] = { label = ("%-8s (%s)"):format(x[1], x[2]), fn = function() l:begin(x[1]) end } end
  l:prompt(p)
end
for i = 1, 9 do DO["choice " .. i] = function(l) local o = l.s.prompt and l.s.prompt.options[i] if not o then return false end o.fn() end end
function DO.account(l)
  local x, key = l:here()
  if not x then return end
  if #accounts.list(x.provider) < 2 then return vim.notify("Only one " .. x.provider .. " account found") end
  l:accounts(x.provider, key, "Open on account:", function(a) l:resume(x, a) end)
end
function DO.pin(l)
  local x = l:here()
  if not x then return end
  x.pinned = not x.pinned
  if x.pinned then x.parked = false end
  l:keep(x, "--pin", x.pinned and "1" or "0")
end
function DO.park(l)
  local x = l:here()
  if not x then return end
  x.parked = not x.parked
  if x.parked then x.pinned = false end
  l:keep(x, "--park", x.parked and "1" or "0")
end
function DO.rename(l)
  local x = l:here()
  if not x then return end
  local name = vim.fn.input({ prompt = "Rename (empty to reset): ", default = draw.name(x), cancelreturn = vim.NIL })
  if name == vim.NIL then return end
  x.alias = vim.trim(name)
  l:keep(x, "--alias", x.alias)
end
function DO.filter(l)
  l.s.prompt = nil
  l.s.filter = vim.trim(vim.fn.input("Filter: ", l.s.filter))
  local first = l.s.filter ~= "" and draw.sections(l.s)[1]
  l:draw(first and draw.key(first[2][1]) or nil)
end
function DO.parked(l) l.s.parked = not l.s.parked l:draw() end
function DO.help(l) l.s.help = not l.s.help l:draw() end
function DO.refresh(l) l:refresh() end
function DO.back(l)
  if l.s.prompt then return l:unprompt() end
  if l.s.filter ~= "" then l.s.filter = "" return l:draw() end
  if l.opts.on_close then l:close() end
end
function L:press(e) return DO[e.action](self, e) end

return L

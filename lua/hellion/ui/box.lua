-- The box one writes in, under a conversation. nvim's own typing; here is what it means.
-- box.new{ win = the conversation's, commands = function() -> { { name, desc, hint }, … }, clip = function() -> file | nil, failed,
--   on(what, …) }: "send" ({ parts = { { text, pasted }, … }, text, images = { [n] = file }, draft }) -> true when taken, else it stays;
--   "answer" (text): what one was asked to write (box:ask); "leave"; "changed": for saving the draft
local engine, draft = require("engine"), require("hellion.ui.draft")
local api = vim.api
local B = { MOST = 8, MENU = 12 } -- (rows: of the box, and of the menu)
B.__index = B
local pastes, marks = api.nvim_create_namespace("hellion.pasted"), api.nvim_create_namespace("hellion.box")
local boxes, paste_wrapped, usual_paste = {}, false, nil

local function mark_pasted(self, before)
  local now = self:lines()
  local from, to = draft.came(before, table.concat(now, "\n"))
  if from then
    local r, c = draft.place(now, from)
    local r2, c2 = draft.place(now, to)
    api.nvim_buf_set_extmark(self.buf, pastes, r, c, { end_row = r2, end_col = c2, end_right_gravity = false })
  end
end

local function hook_paste()
  if paste_wrapped then return end
  paste_wrapped, usual_paste = true, vim.paste
  local before = nil
  vim.paste = function(lines, phase)
    local b = boxes[api.nvim_get_current_buf()]
    if not b then return usual_paste(lines, phase) end
    if phase == -1 or phase == 1 then before = table.concat(b:lines(), "\n") end
    local done = usual_paste(lines, phase)
    if (phase == -1 or phase == 3) and before then
      mark_pasted(b, before)
      before = nil
    end
    return done
  end
end

function B.new(opts)
  local b = setmetatable({ on = opts.on or function() end, clip = opts.clip, commands = opts.commands or function() return {} end, images = {}, hooks = {}, menu = { found = {}, chosen = 1 } }, B)
  b.buf = api.nvim_create_buf(false, true)
  b.win = api.nvim_open_win(b.buf, false, { split = "below", win = opts.win, height = 1 })
  vim.bo[b.buf].filetype = "hellion"
  pcall(vim.treesitter.start, b.buf, "markdown")
  for k, v in pairs({ winfixheight = true, wrap = true, linebreak = true, spell = false, list = false, number = false, relativenumber = false, signcolumn = "no", foldcolumn = "0", cursorline = false,
    statuscolumn = "%#HellionUserBar#%{v:lnum == 1 && v:virtnum == 0 ? ' ❯ ' : '   '}", winhighlight = "HellionUserBar:HellionPrompt" }) do
    api.nvim_set_option_value(k, v, { win = b.win, scope = "local" })
  end
  b:listen()
  b:keys()
  return b
end

function B:lines() return api.nvim_buf_get_lines(self.buf, 0, -1, false) end
function B:empty() return not table.concat(self:lines()):find("%S") end

-- as high as its text, to a point
function B:fit()
  if not api.nvim_win_is_valid(self.win) then return end
  local rows = require("hellion.text_rows")(self.win)
  local high = math.max(1, math.min(B.MOST, rows))
  if high ~= api.nvim_win_get_height(self.win) then api.nvim_win_set_height(self.win, high) end
  if rows <= B.MOST then api.nvim_win_call(self.win, function() vim.fn.winrestview({ topline = 1, skipcol = 0 }) end) end
end

-- images and a command stand out; a command alone tells what it takes
function B:mark()
  api.nvim_buf_clear_namespace(self.buf, marks, 0, -1)
  local lines = self:lines()
  for _, m in ipairs(draft.images(lines, self.images)) do api.nvim_buf_set_extmark(self.buf, marks, m.row, m.from, { end_col = m.to, hl_group = "HellionImage" }) end
  local name = not self.asked and lines[1]:match("^/([%w:_%-]+)")
  if not name then return end
  for _, c in ipairs(self.commands()) do
    if c.name == name then
      api.nvim_buf_set_extmark(self.buf, marks, 0, 0, { end_col = #name + 1, hl_group = "HellionCommand" })
      if c.hint and #lines == 1 and lines[1]:find("^/[%w:_%-]+%s*$") then
        api.nvim_buf_set_extmark(self.buf, marks, 0, #lines[1], { virt_text = { { (lines[1]:find("%s$") and "" or " ") .. c.hint, "HellionDim" } }, virt_text_pos = "inline" })
      end
      return
    end
  end
end

-- what is in it ------------------------------------------------------------------------

local function pasted(self)
  local out = {}
  for _, m in ipairs(api.nvim_buf_get_extmarks(self.buf, pastes, 0, -1, { details = true })) do out[#out + 1] = { m[2], m[3], m[4].end_row or m[2], m[4].end_col or m[3] } end
  return out
end
-- everything, to keep and to put back
function B:draft()
  local files = {}
  for n, f in pairs(self.images) do files[tostring(n)] = f end -- (JSON has no numbers for names)
  local d = { lines = self:lines(), images = files, pastes = pasted(self), cursor = api.nvim_win_get_cursor(self.win) }
  for _, h in ipairs(self.hooks) do if h.save then h.save(d) end end
  return d
end
function B:restore(d)
  api.nvim_buf_clear_namespace(self.buf, pastes, 0, -1)
  api.nvim_buf_set_lines(self.buf, 0, -1, false, d.lines or {})
  self.images = {}
  for n, f in pairs(d.images or {}) do self.images[tonumber(n)] = f end
  for _, p in ipairs(d.pastes or {}) do pcall(api.nvim_buf_set_extmark, self.buf, pastes, p[1], p[2], { end_row = p[3], end_col = p[4], end_right_gravity = false }) end
  if d.cursor then pcall(api.nvim_win_set_cursor, self.win, d.cursor) end
  self:mark() self:fit()
  for _, h in ipairs(self.hooks) do if h.restore then h.restore(d) end end
end
-- a message back in the box, with its files
function B:set(text, files) self:restore({ lines = vim.split(text or "", "\n"), images = draft.files(text or "", files) }) end

-- writing an answer instead of a message: what was there waits meanwhile
function B:ask(asked)
  self.kept = self.kept or self:draft()
  self.asked = asked
  self:set(asked.text or "") self:focus()
end
function B:unask()
  if not self.asked then return end
  local kept = self.kept
  self.asked, self.kept = nil, nil
  self:restore(kept)
  self.on("unasked")
end

-- a message back in the box, above what is being written there. parts: as the daemon has them
function B:before(d)
  if not self:empty() then
    local now, at = self:draft(), #d.lines + 1
    local n = 0
    for k in pairs(d.images or {}) do n = math.max(n, tonumber(k)) end
    vim.list_extend(d.lines, { "" })
    for _, l in ipairs(now.lines) do d.lines[#d.lines + 1] = l:gsub("%[Image #(%d+)%]", function(k) return now.images[k] and ("[Image #%d]"):format(k + n) end) end
    for k, f in pairs(now.images) do d.images[tonumber(k) + n] = f end
    for _, p in ipairs(now.pastes) do d.pastes[#d.pastes + 1] = { p[1] + at, p[2], p[3] + at, p[4] } end
    if now.replies then d.replies = now.replies end
  end
  self:restore(d)
end
function B:focus() api.nvim_set_current_win(self.win) vim.cmd("startinsert!") end

function B:send()
  local lines = self:lines()
  local text = vim.trim(table.concat(lines, "\n"))
  if self.asked then
    local asked = self.asked
    self:unask()
    return self.on("answer", text, asked)
  end
  if text == "" then return end
  if self.on("send", { text = text, parts = draft.parts(lines, pasted(self)), images = vim.deepcopy(self.images), draft = self:draft() }) then
    self:set("") vim.cmd("stopinsert") self.on("leave")
  end
end

function B:paste()
  local file, failed
  if self.clip then file, failed = self.clip() end
  if failed then return vim.notify("Could not save the clipboard image", vim.log.levels.ERROR) end
  local text = vim.fn.getreg("+")
  if file then
    local n = 1
    for k in pairs(self.images) do n = math.max(n, k + 1) end
    self.images[n] = file
    text = ("[Image #%d]"):format(n)
  end
  if text ~= "" then
    local before = not file and table.concat(self:lines(), "\n") or nil
    vim.api.nvim_paste(text, false, -1)
    if before then mark_pasted(self, before) end
  end
end

-- the menu of commands --------------------------------------------------------------------

function B:shut()
  local m = self.menu
  if m.win and api.nvim_win_is_valid(m.win) then api.nvim_win_close(m.win, true) end
  if m.buf and api.nvim_buf_is_valid(m.buf) then pcall(api.nvim_buf_delete, m.buf, { force = true }) end
  self.menu = { found = {}, chosen = 1 }
end
function B:draw_menu()
  local m = self.menu
  if #m.found == 0 then return self:shut() end
  local wide = api.nvim_win_get_width(self.win)
  local nodes = draft.menu(m.found, m.chosen, wide, math.max(1, math.min(B.MENU, api.nvim_win_get_position(self.win)[1] - 1)), engine.blocks)
  local at = { relative = "win", win = self.win, anchor = "SW", row = 0, col = 0, width = wide, height = #nodes, style = "minimal", focusable = false, zindex = 60 }
  if not m.win then
    at.noautocmd = true
    m.buf = api.nvim_create_buf(false, true)
    vim.bo[m.buf].bufhidden = "wipe"
    m.win = api.nvim_open_win(m.buf, false, at)
    vim.wo[m.win].winhighlight = "Normal:Pmenu"
    m.doc = engine.new()
    m.doc:view({ win = m.win })
  else api.nvim_win_set_config(m.win, at) end
  for i = #nodes + 1, m.rows or 0 do nodes[#nodes + 1] = { remove = "row" .. i } end
  m.rows = at.height
  m.doc:apply(nodes)
end
function B:suggest()
  local row, col = unpack(api.nvim_win_get_cursor(self.win))
  local typed = not self.asked and row == 1 and api.nvim_get_mode().mode == "i" and api.nvim_get_current_buf() == self.buf and self:lines()[1]:sub(1, col):match("^/([%w:_%-]*)$")
  if not typed then return self:shut() end
  if typed ~= self.menu.typed then
    self.menu.found, self.menu.chosen, self.menu.typed = draft.matching(self.commands(), typed, vim.fn.matchfuzzy), 1, typed
  end
  self:draw_menu()
end
-- there are other commands than before
function B:recount()
  self:mark()
  local was = self.menu.chosen > 1 and self.menu.found[self.menu.chosen] -- (the first is nobody's choice)
  self.menu.typed = nil
  self:suggest()
  for i, c in ipairs(self.menu.found) do if was and c.name == was.name and i ~= self.menu.chosen then self.menu.chosen = i return self:draw_menu() end end
end
function B:take()
  local c = self.menu.found[self.menu.chosen]
  if not c then return end
  local line, col = self:lines()[1], api.nvim_win_get_cursor(self.win)[2]
  local text = "/" .. c.name .. " "
  api.nvim_buf_set_lines(self.buf, 0, 1, false, { text .. line:sub(col + 1):gsub("^[%w:_%-]*", ""):gsub("^%s*", "") })
  api.nvim_win_set_cursor(self.win, { 1, #text })
  self:shut() self:mark()
end
function B:move(by) self.menu.chosen = (self.menu.chosen - 1 + by) % #self.menu.found + 1 self:draw_menu() end

-- keys and events ------------------------------------------------------------------------------

function B:keys()
  local function map(modes, lhs, fn, desc) vim.keymap.set(modes, lhs, fn, { buffer = self.buf, desc = desc }) end
  map("n", "<CR>", function()
    for _, h in ipairs(self.hooks) do if h.enter and h.enter() == true then return end end
    self:send()
  end, "Send to the agent")
  map({ "n", "i" }, "<C-s>", function() self:send() end, "Send to the agent")
  map({ "n", "i" }, "<C-CR>", function() self:send() end, "Send to the agent")
  map("i", "<C-k>", function() vim.cmd("stopinsert") self.on("leave") end, "Back to the conversation")
  map("i", "<C-v>", function() self:paste() end, "Paste; an image becomes [Image #N]")
  for lhs, fn in pairs({ ["<C-y>"] = self.take, ["<Tab>"] = self.take, ["<CR>"] = self.take, ["<C-n>"] = function(b) b:move(1) end, ["<Down>"] = function(b) b:move(1) end,
    ["<C-p>"] = function(b) b:move(-1) end, ["<Up>"] = function(b) b:move(-1) end }) do
    vim.keymap.set("i", lhs, function()
      if not self.menu.win then
        if lhs == "<CR>" and _G.MiniPairs and _G.MiniPairs.cr then return _G.MiniPairs.cr() end
        return api.nvim_replace_termcodes(lhs, true, false, true)
      end
      vim.schedule(function() fn(self) end)
      return ""
    end, { buffer = self.buf, expr = true, replace_keycodes = false, desc = "Commands" })
  end
end

function B:listen()
  self.group = api.nvim_create_augroup("hellion.box" .. self.buf, {})
  local function on(events, fn) api.nvim_create_autocmd(events, { group = self.group, buffer = self.buf, callback = fn }) end
  on({ "TextChanged", "TextChangedI", "TextChangedP" }, function() self:mark() self:fit() self.on("changed") end)
  on({ "CursorMoved", "CursorMovedI" }, function() self:fit() end)
  on({ "TextChangedI", "CursorMovedI" }, function() self:suggest() end)
  on({ "InsertLeave", "BufLeave" }, function() self:shut() end)
  on("WinLeave", function() if self.asked and self:empty() then self:unask() end end)
  api.nvim_create_autocmd("VimResized", { group = self.group, callback = function() self:fit() end })
  boxes[self.buf] = self
  hook_paste()
end

function B:close()
  self:shut()
  boxes[self.buf] = nil
  api.nvim_del_augroup_by_id(self.group)
  if api.nvim_win_is_valid(self.win) then api.nvim_win_close(self.win, true) end
end

return B

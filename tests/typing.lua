-- A whole session's screen in an nvim of its own, with keys as one presses them.
local root = vim.fn.getcwd()
local engine = vim.env.HELLION_ENGINE or vim.uv.os_homedir() .. "/src/engine"
local nvim = vim.fn.jobstart({ "nvim", "--clean", "--embed", "--headless", "-n" }, { rpc = true })
local function lua(code, ...) return vim.fn.rpcrequest(nvim, "nvim_exec_lua", code, { ... }) end
local function press(k) vim.fn.rpcrequest(nvim, "nvim_input", k) vim.wait(60) end
local function eq(a, b, what) if not vim.deep_equal(a, b) then error(("%s:\n  got  %s\n  not  %s"):format(what, vim.inspect(a), vim.inspect(b)), 2) end end
local function try(name, fn)
  local ok, err = xpcall(fn, debug.traceback)
  print((ok and "ok   " or "FAIL ") .. name .. (ok and "" or "\n" .. err))
  if not ok then vim.fn.jobstop(nvim) os.exit(1) end
end
lua([[
  local root, engine = ...
  vim.opt.rtp:prepend(root)
  package.path = engine .. "/lua/?.lua;" .. engine .. "/lua/?/init.lua;" .. package.path
  vim.o.termguicolors, vim.o.lines, vim.o.columns = true, 40, 80
  vim.g.clipboard = { name = "none", copy = { ["+"] = function() end, ["*"] = function() end }, paste = { ["+"] = function() return { { vim.g.clip or "" }, "v" } end, ["*"] = function() return { { "" }, "v" } end } }
  require("hellion.markdown").highlights()
  said, file = {}, nil
  ASK = { id = "s1", kind = "tool", name = "AskUserQuestion", ask = { questions = { { header = "Colour", question = "Which?", options = { { label = "Red", description = "" } } } } } }
  s = require("hellion.ui.screen").new({ items = { { id = "u1", kind = "user", ts = "20:28", text = "Hello" }, ASK }, label = "claude", cwd = "/tmp",
    commands = function() return { { name = "compact", desc = "shorten", hint = "[what to keep]" }, { name = "clear", desc = "anew" }, { name = "re:compose", desc = "x" } } end,
    clip = function() return file end, on = function(what, ...) said[#said + 1] = { what, ... } return what == "send" end })
  function rows(buf) return vim.api.nvim_buf_get_lines(buf or s.box.buf, 0, -1, false) end
]], root, engine)
local function box() return lua("return rows()") end
local function last() return lua("for i = #said, 1, -1 do if said[i][1] ~= 'changed' then return said[i] end end") end

try("writing: typed and pasted text, images, sent as such; the box grows and is empty after", function()
  press("i") press("see ")
  lua("vim.api.nvim_paste('one\\ntwo', false, -1)") press(" it ")
  lua("file = '/tmp/a.png'") press("<C-v>") lua("file = nil") press(" ok")
  eq(box(), { "see one", "two it [Image #1] ok" }, "in the box")
  eq(lua("return vim.api.nvim_win_get_height(s.box.win)"), 2, "its height")
  local d = lua("return s.box:draft()")
  press("<C-s>")
  local m = last()
  eq({ m[1], m[2].parts }, { "send", { { "see ", false }, { "one\ntwo", true }, { " it ", false }, { "[Image #1]", true }, { " ok", false } } }, "sent")
  eq({ box(), lua("return { vim.api.nvim_win_get_height(s.box.win), vim.api.nvim_get_current_win() == s.win, vim.fn.mode() }") }, { { "" }, { 1, true, "n" } }, "after")
  lua("s.box:restore(...)", d)
  local e = lua("return s.box:draft()") e.cursor = d.cursor -- (one cell less far outside insert)
  eq(e, d, "kept and put back") lua("s.box:set('')")
end)
try("commands: the menu, the choice, what it takes", function()
  press("i") press("/c")
  eq(lua("return s.box.menu.win and rows(vim.api.nvim_win_get_buf(s.box.menu.win))"), { " /compact     shorten", " /clear       anew", " /re:compose  x" }, "menu")
  press("<Down>") press("<Up>") press("<Tab>")
  eq({ box(), lua("return s.box.menu.win == nil") }, { { "/compact " }, true }, "taken")
  press("<BS><BS><BS><BS><BS><BS><BS>") press("xq")
  eq(lua("return s.box.menu.win == nil"), true, "none such, no menu")
  press("<Esc>") press("dd") press("<C-w>k")
end)
try("an answer in one's own words: the draft waits and comes back", function()
  press("i") press("draft") press("<Esc>") press("<C-w>k")
  lua("for l, t in ipairs(rows(vim.api.nvim_win_get_buf(s.win))) do if t:find('Other') or t:find('own') then vim.api.nvim_win_set_cursor(s.win, { l, 0 }) end end")
  press("<CR>")
  eq({ box(), lua("return s.talk.state.status.state") }, { { "" }, "answering" }, "asked")
  press("blue") press("<C-s>") press("<Esc>")
  eq({ box(), lua("return { s.talk.state.picks.s1[1].other, not s.talk.state.status }") }, { { "draft" }, { "blue", true } }, "said")
end)
try("the line of facts fits any width", function()
  lua("s:facts({ name = 'The name of it', folder = '/a/hellion', branch = 'main', model = 'Opus', effort = 'high', context = 61, limits = { { '5h', 20, os.time() + 3600 }, { '7d', 90 } }, agents = 2, account = { name = 'work', email = 'a@b.c' } })")
  local seen = {}
  for cols = 150, 30, -1 do
    lua("vim.o.columns = ...", cols)
    local n = lua("s:line() local x = vim.api.nvim_eval_statusline((vim.wo[s.win].statusline:gsub('%%=', '')), { winid = s.win, maxwidth = 999 }) return { x.width, x.str }")
    if n[1] + 2 > cols and cols > 55 then error(cols .. ": " .. n[2]) end
    if cols % 30 == 0 then seen[#seen + 1] = n[2] end
  end
  assert(seen[1]:gsub("%d%d:%d%d", "TIME"):find("The name of it · hellion (main) · Opus high · ctx ━━━━━─── 61% · 5h 20% ↻TIME · 7d 90% · work (a@b.c) · ", 1, true), seen[1])
  eq(seen[#seen]:find("Opus") ~= nil, true, "the model is always there")
end)
vim.fn.jobstop(nvim)
os.exit(0)

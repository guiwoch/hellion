-- A session from end to end: an nvim, the daemon, a fake agent.   DAEMON=…/helliond nvim --clean --headless -l tests/app.lua
local root, engine = vim.fn.getcwd(), vim.env.HELLION_ENGINE or vim.uv.os_homedir() .. "/src/engine"
local daemon = vim.env.DAEMON or vim.uv.os_homedir() .. "/src/hellion-daemon/target/release/helliond"
if vim.fn.executable(daemon) == 0 then print("skip  no daemon to try it with") os.exit(0) end
local home = vim.fn.tempname()
vim.fn.mkdir(home .. "/store", "p")
vim.fn.writefile({ vim.json.encode({ fake = { command = { "python3", vim.fs.dirname(daemon) .. "/../../tests/agent.py" } }, options = { command = { "python3", vim.fs.dirname(daemon) .. "/../../tests/agent.py", "options" } } }) }, home .. "/providers.json")
local env = { HELLION_HOME = home, HELLION_PROVIDERS = home .. "/providers.json", AGENT_STORE = home .. "/store", HELLION_LINGER_MS = "500",
  HELLION_SESSIONS_STATE = home .. "/state.json", HELLION_CLAUDE_DIRS = home .. "/none", HELLION_NO_AGY = "1", HERDR_ENV = "" }
local function window()
  local nvim = vim.fn.jobstart({ "nvim", "--clean", "--embed", "--headless", "-n" }, { rpc = true, env = env })
  local w = {}
  function w.lua(code, ...) return vim.fn.rpcrequest(nvim, "nvim_exec_lua", code, { ... }) end
  function w.press(k) vim.fn.rpcrequest(nvim, "nvim_input", k) vim.wait(40) end
  function w.text() return w.lua("local t = {} for _, l in ipairs(vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(a.screen.win), 0, -1, false)) do if l:find('%S') then t[#t + 1] = vim.trim(l) end end return table.concat(t, '\\n')") end
  function w.state() return w.lua("return (a.things:get('session') or {}).state") end
  function w.close() vim.fn.jobstop(nvim) end
  function w.open(opts)
    w.lua([[local root, engine, opts = ...
      vim.opt.rtp:prepend(root)
      package.path = engine .. "/lua/?.lua;" .. engine .. "/lua/?/init.lua;" .. package.path
      vim.o.termguicolors, vim.o.lines, vim.o.columns, vim.g.mapleader = true, 50, 100, " "
      require("hellion.markdown").highlights()
      require("engine").motion.on = false
      opts.root = root
      a = require("hellion.app").open(opts)]], root, engine, opts)
  end
  return w
end
local function eq(a, b, what) if not vim.deep_equal(a, b) then error(("%s:\n  got  %s\n  not  %s"):format(what, vim.inspect(a), vim.inspect(b)), 2) end end
local function until_(what, fn, show) if not vim.wait(5000, fn, 10) then error("never: " .. what .. "\n" .. (show and show() or ""), 2) end end
local failed = false
local function try(name, fn)
  if failed then return end
  local ok, err = xpcall(fn, debug.traceback)
  print((ok and "ok   " or "FAIL ") .. name .. (ok and "" or "\n" .. err))
  failed = not ok
end

local one, two, id = window(), window(), nil
try("a session begins, a message goes, the answer comes", function()
  one.open({ provider = "fake", folder = home, daemon = { daemon } })
  until_("idle", function() return one.state() == "idle" end, one.text)
  one.press("i") one.press("say one **two** ; call Read ; say the end") one.press("<C-s>")
  until_("done", function() return one.text():find("the end\n") and one.state() == "idle" end, one.text)
  until_("the row that says so", function() return one.lua("return a.screen.talk.state.status.state") == "done" end)
  assert(one.text():find("work · 1 step", 1, true), one.text())
  eq(one.lua("return a.screen.known.model"), "Small", "the model")
end)
try("a second window on it shows the same, and sees what the first one does", function()
  id = one.lua("return a.id")
  two.open({ session = id, daemon = { daemon } })
  until_("the same", function() return two.text() == one.text() end, function() return one.text() .. "\n-----\n" .. two.text() end)
  one.press("i") one.press("allow") one.press("<C-s>")
  until_("it asks in both", function() return two.text():find("Do you want to proceed") and one.text():find("Do you want to proceed") end, two.text)
  two.lua("for l, t in ipairs(vim.api.nvim_buf_get_lines(0, 0, -1, false)) do if t:find('Yes') then vim.api.nvim_win_set_cursor(0, { l, 0 }) end end")
  two.press("<CR>")
  until_("the agent was told", function() return one.text():find('"optionId": "y"', 1, true) end, one.text)
  until_("the same again", function() return two.state() == "idle" and one.state() == "idle" and two.text() == one.text() end, function() return one.text() .. "\n-----\n" .. two.text() end)
end)
try("the window closes, the agent works on; opened again, all is there, the draft too", function()
  one.press("i") one.press("say still here ; wait") one.press("<C-s>")
  until_("at it", function() return one.state() == "working" end)
  one.press("i") one.press("half a sen")
  vim.wait(700)
  one.close() two.close()
  one = window()
  one.open({ session = id, daemon = { daemon } })
  until_("still at it", function() return one.state() == "working" and one.text():find("\nstill here", 1, true) end, one.text)
  until_("the draft", function() return one.lua("return a.screen.box:lines()[1]") == "half a sen" end, function() return vim.inspect(one.lua("return a.screen.box:lines()")) end)
  one.press(" ai")
  until_("stopped", function() return one.lua("return (a.screen.talk.state.status or {}).state") == "interrupted" end, one.text)
end)
try("the model and its effort are picked from a list, by keys and by a command", function()
  two = window()
  two.open({ provider = "options", folder = home, daemon = { daemon } })
  until_("idle", function() return two.state() == "idle" end, two.text)
  local function value(i) return two.lua("return tostring(a.things:get('session').options[...].value)", i) end
  two.press(" am")
  until_("the list", function() return two.text():find("Effort:  Default · Low · [High]", 1, true) end, two.text)
  two.press("<Left>")
  until_("less effort, said in the open list", function() return value(2) == "low" and two.text():find("[Low] · High", 1, true) end, two.text)
  two.press("j") two.press("<CR>")
  until_("another model, the same effort", function() return value(1) == "huge" and value(2) == "low" end, two.text)
  assert(not two.text():find("Effort:", 1, true), "closed once picked: " .. two.text())
  two.press("i") two.press("/fast true") two.press("<C-s>") until_("fast", function() return value(3) == "true" end, two.text) two.press("i") two.press("<C-u>/model bi") two.press("<C-s>")
  until_("by a command", function() return value(1) == "big" end, two.text)
  two.press("i") two.press("<C-u>/settings") two.press("<C-s>")
  until_("settings", function() return two.text():find("Settings", 1, true) and two.text():find("Fast mode", 1, true) end, two.text)
  two.press("<Esc>")
  assert(not two.text():find("Settings", 1, true), two.text())
end)
try("from session to session in one window, each with its own draft", function()
  local first = two.lua("return a.id")
  two.press("i") two.press("say from the first") two.press("<C-s>")
  until_("answered", function() return two.text():find("\nfrom the first", 1, true) and two.state() == "idle" end, two.text)
  two.press("i") two.press("half of it") two.press("<Esc>") two.lua("vim.api.nvim_set_current_win(a.screen.win)")
  two.press(" al")
  local function list() return two.lua("return table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), '\\n')") end
  until_("the list", function() return list():find("New session", 1, true) and list():find("▸ ○ say from the first", 1, true) end, list)
  two.press("<Esc>")
  until_("back from it", function() return list():find("from the first", 1, true) and not list():find("New session", 1, true) end, list)
  two.press(" al")
  until_("again", function() return list():find("● allow", 1, true) or list():find("say one", 1, true) end, list)
  two.lua("vim.fn.search('say one')") two.press("<CR>")
  until_("the other one", function() return two.lua("return a.id") == id and two.text():find("the end\n", 1, true) end, two.text)
  two.lua("a:switch({ session = ... })", first)
  until_("the first, and its draft", function() return two.lua("return a.id") == first and two.state() == "idle" and two.lua("return a.screen.box:lines()[1]") == "half of it" end, two.text)
  two.press("i") two.press("<C-u>/clear") two.press("<C-s>")
  until_("a new one", function() return two.lua("return a.id") ~= first and two.state() == "idle" end, two.text)
  eq(two.text():find("from the first", 1, true), nil, "nothing of the other")
  eq(two.lua("return a.screen.box:empty()"), true, "nor what was being written")
  two.lua("a.screen.box:set('')")
  two.lua("a:switch({ session = ... })", first)
  until_("back", function() return two.text():find("\nfrom the first", 1, true) end, function() return two.text() .. vim.inspect(two.lua("return a.screen.box:lines()")) end)
end)
pcall(one.close) pcall(two.close)
vim.wait(900) -- (the agent and the daemon end by themselves)
vim.system({ daemon, "do", "daemon.stop" }, { env = env }):wait()
vim.fn.delete(home, "rf")
os.exit(failed and 1 or 0)

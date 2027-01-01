-- A session from end to end: an nvim, the daemon, a fake agent.   DAEMON=…/helliond nvim --clean --headless -l tests/app.lua
local root, engine = vim.fn.getcwd(), vim.env.HELLION_ENGINE or vim.uv.os_homedir() .. "/src/engine"
local daemon = vim.env.DAEMON or vim.uv.os_homedir() .. "/src/hellion-daemon/target/release/helliond"
if vim.fn.executable(daemon) == 0 then print("skip  no daemon to try it with") os.exit(0) end
local home = vim.fn.tempname()
vim.fn.mkdir(home .. "/store", "p")
vim.fn.writefile({ vim.json.encode({ fake = { command = { "python3", vim.fs.dirname(daemon) .. "/../../tests/agent.py" } } }) }, home .. "/providers.json")
local env = { HELLION_HOME = home, HELLION_PROVIDERS = home .. "/providers.json", AGENT_STORE = home .. "/store", HELLION_LINGER_MS = "500" }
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
pcall(one.close) pcall(two.close)
vim.wait(900) -- (the agent and the daemon end by themselves)
vim.system({ daemon, "do", "daemon.stop" }, { env = env }):wait()
vim.fn.delete(home, "rf")
os.exit(failed and 1 or 0)

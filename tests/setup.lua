-- Hellion as one starts it, on a terminal of its own: nothing of one's own nvim in it, its keys, its looks.
-- nvim --clean --headless -l tests/setup.lua
local root = vim.fn.getcwd()
local daemon = vim.env.DAEMON or vim.fs.dirname(root) .. "/hellion-daemon/target/release/helliond"
if vim.fn.executable(daemon) == 0 then print("skip  no daemon to start it with") os.exit(0) end
local home = vim.fn.tempname()
vim.fn.mkdir(home .. "/store", "p")
vim.fn.writefile({ vim.json.encode({ claude = { command = { "python3", vim.fs.dirname(daemon) .. "/../../tests/agent.py" } } }) }, home .. "/providers.json")
local sock = home .. "/nvim"
local env = { TERM = "xterm-256color", COLORTERM = "truecolor", NVIM_LISTEN_ADDRESS = sock, NVIM = "", TMUX = "", HERDR_ENV = "", HELLION_HOME = home, HELLION_DAEMON = daemon,
  HELLION_PROVIDERS = home .. "/providers.json", AGENT_STORE = home .. "/store", HELLION_LINGER_MS = "300",
  HELLION_SESSIONS_STATE = home .. "/state.json", HELLION_CLAUDE_DIRS = home .. "/none", HELLION_NO_AGY = "1" }
local job = vim.fn.jobstart({ root .. "/hellion-next", home }, { pty = true, width = 100, height = 40, env = env })
local ch
vim.wait(5000, function() local ok, c = pcall(vim.fn.sockconnect, "pipe", sock, { rpc = true }) ch = ok and c > 0 and c or nil return ch ~= nil end, 20)
assert(ch, "it doesn't start")
vim.wait(5000, function() return vim.fn.rpcrequest(ch, "nvim_exec_lua", "return package.loaded['hellion.setup'] ~= nil and require('hellion.setup').launcher ~= nil", {}) end, 20)
local function lua(code, ...) return vim.fn.rpcrequest(ch, "nvim_exec_lua", code, { ... }) end
local function press(k, ms) vim.fn.rpcrequest(ch, "nvim_input", k) vim.wait(ms or 60) end
local function screen() return lua("vim.cmd.redraw() local o = {} for y = 1, vim.o.lines do local t = {} for x = 1, vim.o.columns do t[x] = vim.fn.screenstring(y, x) end o[y] = table.concat(t):gsub('%s+$', '') end return table.concat(o, '\\n')") end
local function eq(a, b, what) if not vim.deep_equal(a, b) then error(("%s: got %s, not %s"):format(what or "", vim.inspect(a), vim.inspect(b)), 2) end end
local function until_(what, fn) if not vim.wait(5000, fn, 20) then error("never: " .. what .. "\n" .. screen(), 2) end end
local bad = false
local function try(name, fn)
  local ok, err = xpcall(fn, debug.traceback)
  print((ok and "ok   " or "FAIL ") .. name .. (ok and "" or "\n" .. err))
  bad = bad or not ok
end
local STATE = "return (require('hellion.setup').app.things:get('session') or {}).state"

try("the list of sessions first; a new one from there", function()
  until_("the list", function() return screen():find("+ New session", 1, true) and screen():find("no matching sessions", 1, true) end)
  press("n") until_("which agent", function() return screen():find("❯ 1. claude", 1, true) end)
  press("1") vim.wait(200)
  if lua("return require('hellion.setup').app == nil") then press("1") end -- (several accounts on this computer: the first)
  until_("open", function() return lua("return require('hellion.setup').app ~= nil and vim.o.laststatus == 0 and #vim.api.nvim_list_tabpages() == 1") end)
end)
try("starts, with nothing of one's own nvim, and without a word", function()
  until_("idle", function() return lua(STATE) == "idle" end)
  local own = lua("return { vim.fn.stdpath('config'), vim.fn.stdpath('data') .. '/site' }")
  for _, p in ipairs(lua("return vim.opt.rtp:get()")) do for _, o in ipairs(own) do assert(not vim.startswith(p, o), p) end end
  -- (this terminal of the test's answers no questions; nvim says so)
  for l in lua("return vim.api.nvim_exec2('messages', { output = true }).output"):gmatch("[^\n]+") do assert(l:find("E1568"), l) end
  eq(lua("return vim.g.colors_name"), "gruber-darker")
end)
try("numbers, the cursor's line, the line of facts without a band", function()
  eq(lua("local w = vim.wo[require('hellion.setup').app.screen.win] return { w.number, w.relativenumber, w.cursorline, w.wrap, w.winhighlight }"), { true, true, true, false, "StatusLine:HellionRule,StatusLineNC:HellionRule" })
  eq(lua("return { vim.o.laststatus, vim.o.scrolloff, vim.o.clipboard }"), { 0, 4, "unnamedplus" })
end)
try("writing: brackets close, it is sent and answered", function()
  press("i") press("say f(x") eq(lua("return vim.api.nvim_get_current_line()"), "say f(x)")
  press(")") eq(lua("return vim.api.nvim_get_current_line()"), "say f(x)")
  press(" it's don't \"") eq(lua("return vim.api.nvim_get_current_line()"), "say f(x) it's don't \"\"")
  press("<C-s>")
  until_("the answer", function() return screen():find("\n[ %d]+f%(x%) it's") and screen():find("✓ done", 1, true) end)
end)
try("the key that begins others shows them, and they work from there", function()
  press("<C-k>", 150) press(" ", 500)
  assert(screen():find("a  +this session", 1, true), screen())
  press("a", 100)
  assert(screen():find("m  Model", 1, true), screen())
  press("<Esc>", 100)
  assert(not screen():find("m  Model", 1, true), screen())
end)
try("half a window down, in steps, and where nvim would be", function()
  press("i") press("<Esc>") press(":call setline(1, 'say ' . join(map(range(90), 'v:val'), '\"..\"'))<CR>") press("<C-s>", 300)
  press("<C-k>") press("gg", 200)
  local function at() return lua("return { vim.fn.line('.'), vim.fn.line('w0') }") end
  eq(at()[1], 1) press("<C-d>", 250)
  local now = at()
  assert(now[1] > 5, vim.inspect(now))
  press("<C-u>", 250) eq(at()[1], 1)
  press("gg") eq(lua("return vim.fn.maparg('gh', 'n', false, true).desc"), "Jump to what you type")
  press("gh") press("done", 150) press("<Esc>")
end)
if pcall(lua, "vim.cmd('qa!')") then end
vim.wait(1200, function() return vim.fn.jobwait({ job }, 0)[1] ~= -1 end, 20)
vim.fn.jobstop(job)
vim.wait(900)
vim.system({ daemon, "do", "daemon.stop" }, { env = { HELLION_HOME = home } }):wait()
vim.fn.delete(home, "rf")
os.exit(bad and 1 or 0)

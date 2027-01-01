-- The list of sessions, drawn by today's and by the engine: every cell compared (but titles in wide characters that are cut: today's are cut too late); then what one does in it.
-- nvim --clean --headless -l tests/screen.lua tests/launcher.lua 100 60
local root = vim.fn.getcwd()
local engine = vim.env.HELLION_ENGINE or vim.uv.os_homedir() .. "/src/engine"
vim.opt.rtp:prepend(root)
package.path = engine .. "/lua/?.lua;" .. engine .. "/lua/?/init.lua;" .. package.path
vim.o.termguicolors, vim.o.laststatus, vim.o.swapfile = true, 2, false
local home = vim.fn.resolve(vim.fn.tempname())
local here = home .. "/work"
vim.fn.mkdir(here .. "/sub", "p") vim.fn.mkdir(home .. "/c/p", "p")
vim.env.HOME, vim.env.HELLION_SESSIONS_STATE, vim.env.HELLION_CLAUDE_DIRS, vim.env.HELLION_NO_AGY, vim.env.HERDR_ENV = home, home .. "/state.json", home .. "/c", "1", ""
vim.env.HELLION_HOME, vim.env.CLAUDE_CONFIG_DIR = home .. "/daemon", nil
local function file(id, age, cwd, title, x)
  local path = home .. "/c/p/" .. id .. ".jsonl"
  vim.fn.writefile({ vim.json.encode({ type = "user", cwd = cwd, gitBranch = x and x.branch, message = { content = title } }), vim.json.encode({ type = "last-prompt", lastPrompt = x and x.last or title }), (" "):rep(x and x.size or 10) }, path)
  vim.uv.fs_utime(path, os.time() - age, os.time() - age)
end
file("a1", 20, here, "Fix the view", { branch = "main", last = "and then run the tests, " .. ("all of them "):rep(20), size = 90000 })
file("a2", 7000, here .. "/sub", "Naïve 日本語 title")
file("b1", 90000, home .. "/elsewhere", "Another thing", { size = 3000000 })
file("b2", 4e5, home, "At home") file("b4", 5e5, home .. "/elsewhere", "A " .. ("long title "):rep(20)) file("b3", 4e6, "/opt/x", "Long ago") file("p1", 100, here, "Kept on top") file("k1", 100, here, "Put away")
vim.fn.writefile({ vim.json.encode({ sessions = { ["claude:p1"] = { pinned = true, alias = "My own name" }, ["claude:k1"] = { parked = true } } }) }, home .. "/state.json")
require("hellion.markdown").highlights()

local bad = 0
local function try(name, fn) local ok, why = xpcall(fn, debug.traceback) print((ok and "ok   launcher: " or "FAIL launcher: ") .. name .. (ok and "" or "\n" .. why)) if not ok then bad = 1 end end
local function grid()
  vim.cmd("redraw!")
  vim.api.nvim__inspect_cell(1, 0, 0)
  vim.cmd("redraw!")
  local out = {}
  for y = 1, vim.o.lines - 1 do
    out[y] = {}
    for x = 1, vim.o.columns do
      local c = vim.api.nvim__inspect_cell(1, y - 1, x - 1)
      local hl = c[2] or {}
      out[y][x] = { c[1], ("%s %s %s%s"):format(hl.foreground, hl.background or vim.api.nvim_get_hl(0, { name = "Normal" }).bg, hl.bold and "b" or "", hl.italic and "i" or "") }
    end
  end
  return out
end
local function press(k) vim.api.nvim_feedkeys(vim.keycode(k), "mtx", false) vim.wait(60) end
local function text() return table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n") end
local STEPS = { { "as it opens" }, { "parked too", "H" }, { "on a session", "jjjj" }, { "keys", "?" }, { "a new one: which agent", "?n" }, { "the second", "j" }, { "filtered", "<Esc>/thing<CR>" } }
local function shots(open)
  local out = {}
  open()
  assert(vim.wait(4000, function() return text():find("Long ago") end, 20), text())
  vim.wait(100)
  for i, s in ipairs(STEPS) do if s[2] then press(s[2]) end out[i] = { grid(), vim.api.nvim_win_get_cursor(0)[1] } end
  return out
end
local opened
local old = shots(function() require("hellion.sessions").open({ root = root, cwd = here, current_sid = "a1", on_open = function() end, on_close = function() end }) end)
vim.cmd("enew")
require("engine").motion.on = false
local fake = vim.fs.dirname(root) .. "/hellion-daemon/target/release/helliond"
local launcher = require("hellion.launcher")
local l
local new = shots(function() l = launcher.open({ root = root, folder = here, current = "a1", daemon = { vim.env.DAEMON or fake }, env = { HELLION_LINGER_MS = "300" }, on_open = function(x) opened = x end, on_close = function() opened = "closed" end }) end)
for i, s in ipairs(STEPS) do
  try("as today's, " .. s[1], function()
    local chars, colours, first = 0, 0, nil
    for y, row in ipairs(old[i][1]) do
      for x, c in ipairs(row) do
        local n = new[i][1][y][x]
        if c[1] ~= n[1] then chars = chars + 1 first = first or { y, x, c, n } elseif c[2] ~= n[2] then colours = colours + 1 first = first or { y, x, c, n } end
      end
    end
    assert(chars + colours == 0 and old[i][2] == new[i][2], ("%d other characters, %d other colours, cursor %d not %d\n%s"):format(chars, colours, new[i][2], old[i][2], vim.inspect(first)))
  end)
end
try("a session is opened as what it is", function()
  press("<CR>")
  assert(opened and opened.provider == "claude" and opened.agent_session == "b1" and opened.folder == home .. "/elsewhere" and opened.title == "Another thing" and not opened.agent_env, vim.inspect(opened))
end)
local function again() opened = nil l = launcher.open({ root = root, folder = here, daemon = { vim.env.DAEMON or fake }, env = {}, on_open = function(x) opened = x end, on_close = function() opened = "closed" end }) assert(vim.wait(4000, function() return text():find("Long ago") end, 20)) vim.wait(100) end
try("pinned, and kept so", function()
  again()
  vim.fn.search("Another thing") vim.wait(50) press("s")
  assert(vim.wait(3000, function() local f = io.open(home .. "/state.json") local t = f and f:read("a") or "" if f then f:close() end return t:find("claude:b1") end, 20), "not written")
  vim.wait(300)
  local t = text()
  assert(t:find("Another thing") < t:find("Here ·"), t)
end)
try("one open elsewhere asks first; a new one; away", function()
  l.elsewhere = { a1 = { status = "working", where = "in another herdr tab" } } l:gather() vim.wait(60)
  vim.fn.search("Fix the view") vim.wait(50) press("<CR>")
  assert(not opened and text():find("may fork", 1, true), text())
  press("2") assert(not opened and not text():find("may fork", 1, true))
  press("n") press("1")
  assert(opened and opened.provider == "claude" and opened.folder == here and not opened.agent_session, vim.inspect(opened))
  again() press("<Esc>") assert(opened == "closed" and #vim.api.nvim_list_tabpages() == 1)
end)
try("what the daemon knows and what the agents know is one list", function()
  local all, live = launcher.merge({ { provider = "claude", id = "x", title = "X", mtime = 5 } }, {}, { d1 = { provider = "claude", agent_session = "x", state = "idle" }, d2 = { provider = "agy", agent_session = "y", title = "Y", used = 9000, folder = "/f" }, d3 = { provider = "claude" } })
  assert(vim.deep_equal(all, { { provider = "agy", id = "y", title = "Y", cwd = "/f", mtime = 9, session = "d2" }, { provider = "claude", id = "x", title = "X", mtime = 5, session = "d1" } }), vim.inspect(all))
  assert(vim.deep_equal(live, { x = { status = "idle", ours = true } }))
end)
vim.fn.delete(home, "rf")
finish(bad)

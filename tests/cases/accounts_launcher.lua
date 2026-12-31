-- Launcher accounts: a new session on a provider with several accounts asks
-- which; one with a single account doesn't; A opens a session on another.
local root = vim.env.HELLION_ROOT
local fake = vim.env.HELLION_FAKE
local T = dofile(root .. "/tests/lib.lua")

package.path = root .. "/lua/?.lua;" .. root .. "/lua/?/init.lua;" .. package.path

local home = fake .. "/acct_home"
vim.fn.mkdir(home .. "/.claude", "p")
vim.fn.mkdir(home .. "/.claude-work", "p")
vim.fn.writefile({ vim.json.encode({ oauthAccount = { emailAddress = "alice@corp.io", organizationName = "Acme Corp" } }) },
  home .. "/.claude-work/.claude.json")
vim.env.HOME = home
vim.env.CLAUDE_CONFIG_DIR = nil
vim.env.CODEX_HOME = nil

local proj = fake .. "/claude_projects/proj_a"
vim.fn.mkdir(proj, "p")
vim.env.HELLION_CLAUDE_DIRS = fake .. "/claude_projects"
vim.env.HELLION_SESSIONS_STATE = fake .. "/sessions_state.json"
vim.env.HELLION_NO_AGY = "1"
vim.fn.writefile({
  vim.json.encode({ type = "user", uuid = "u1", cwd = "/tmp/proj-one", message = { role = "user", content = "Fix login flow" } }),
  vim.json.encode({ type = "ai-title", aiTitle = "Fix login flow" }),
}, proj .. "/sess-a.jsonl")

local picked = nil
local ST = require("hellion.sessions").open({
  standalone = true,
  root = root,
  cwd = "/tmp/proj-one",
  on_open = function(choice) picked = choice end,
})
T.wait(4000, function() return not ST.loading and #ST.sessions == 1 end, "launcher loaded")

-- n -> claude: two accounts, so the account choice comes before the folder
T.keys("n")
T.wait(2000, function() return T.text(ST.buf):find("Claude Code via ACP", 1, true) ~= nil end, "provider choices")
T.keys("1")
T.wait(2000, function() return T.text(ST.buf):find("Account (claude):", 1, true) ~= nil end, "account choices")
local txt = T.text(ST.buf)
T.assert(txt:find("default", 1, true) and txt:find("current", 1, true), "default not marked current:\n" .. txt)
T.assert(txt:find("alice@corp.io · Acme Corp", 1, true), "work account not described:\n" .. txt)
T.assert(ST.prompt.sel == 1, "current account should be selected")
local orig_input = vim.fn.input
vim.fn.input = function() return "" end
T.keys("2")
T.wait(2000, function() return picked ~= nil end, "new session opened")
T.assert(picked.mode == "new" and picked.provider == "claude" and picked.account and picked.account.name == "work",
  "unexpected new choice: " .. vim.inspect(picked))
T.pass("launcher: new claude session asks which of its accounts")

-- n -> codex: one account, straight to the folder
picked = nil
T.keys("n")
T.wait(2000, function() return T.text(ST.buf):find("Codex via ACP", 1, true) ~= nil end, "provider choices again")
T.keys("3")
T.wait(2000, function() return picked ~= nil end, "codex new session opened")
T.assert(picked.provider == "codex" and picked.account == nil, "codex should not ask: " .. vim.inspect(picked))
T.pass("launcher: provider with one account is not asked")
vim.fn.input = orig_input

-- <CR> resumes on the current account, A offers the others
picked = nil
T.goto_pat(ST.win, "Fix login flow")
T.keys("<CR>")
T.wait(2000, function() return picked ~= nil end, "resume")
T.assert(picked.mode == "resume" and picked.account == nil, "<CR> should not ask: " .. vim.inspect(picked))
picked = nil
T.goto_pat(ST.win, "Fix login flow")
T.keys("A")
T.wait(2000, function() return T.text(ST.buf):find("Open on account:", 1, true) ~= nil end, "A choices")
T.keys("2")
T.wait(2000, function() return picked ~= nil end, "resume on work")
T.assert(picked.mode == "resume" and picked.id == "sess-a" and picked.account.config_dir == home .. "/.claude-work",
  "A should resume on work: " .. vim.inspect(picked))
T.pass("launcher: <CR> keeps the account, A opens the session on another")

T.done()

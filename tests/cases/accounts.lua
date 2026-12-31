-- Provider accounts: discovery, statusline display, mid-chat switching via
-- <leader>ad -> Account and /account, and what a restart hands hellion.sh.
local root = vim.env.HELLION_ROOT
local fake = vim.env.HELLION_FAKE
local T = dofile(root .. "/tests/lib.lua")

-- Isolated HOME with two Claude accounts (~/.claude and ~/.claude-work)
local home = fake .. "/acct_home"
vim.fn.mkdir(home .. "/.claude", "p")
vim.fn.mkdir(home .. "/.claude-work", "p")
vim.fn.writefile({ vim.json.encode({
  oauthAccount = {
    emailAddress = "alice@example.com",
    organizationName = "alice@example.com's Organization",
    organizationType = "claude_pro",
  },
}) }, home .. "/.claude.json")
vim.fn.writefile({ vim.json.encode({
  oauthAccount = {
    emailAddress = "alice@corp.io",
    organizationName = "Acme Corp",
    organizationType = "claude_team",
  },
}) }, home .. "/.claude-work/.claude.json")

vim.env.HOME = home
vim.env.CLAUDE_CONFIG_DIR = nil
vim.env.HELLION_ACP_LABEL = "claude"

package.path = root .. "/lua/?.lua;" .. root .. "/lua/?/init.lua;" .. package.path
local accounts = require("hellion.accounts")

-- 1. Discovery and lookup
local list = accounts.list("claude")
T.assert(#list == 2, "expected 2 accounts, got " .. #list)
T.assert(list[1].name == "default" and list[1].email == "alice@example.com" and list[1].current,
  "unexpected default account: " .. vim.inspect(list[1]))
T.assert(list[2].name == "work" and list[2].email == "alice@corp.io" and not list[2].current,
  "unexpected work account: " .. vim.inspect(list[2]))
T.assert(accounts.find("claude", "work").config_dir == home .. "/.claude-work", "find('work') failed")
T.assert(accounts.find("claude", "next").name == "work", "find('next') should cycle to work")
T.assert(accounts.find("claude", home .. "/.claude-work/", true).name == "work", "find by folder failed")
T.assert(accounts.find("claude", "corp", true) == nil, "exact find matched an email substring")
T.assert(#accounts.list("agy") == 0 and not accounts.supports("agy"), "agy has no accounts table")
T.pass("accounts: discovers ~/.claude and ~/.claude-work with oauth metadata")

-- 1b. Not Claude-only: Codex folders the same way, -a applies per provider
vim.fn.mkdir(home .. "/.codex", "p")
vim.fn.mkdir(home .. "/.codex-work", "p")
local cl = accounts.list("codex")
T.assert(#cl == 2 and cl[2].name == "work" and cl[2].env == "CODEX_HOME", "codex accounts: " .. vim.inspect(cl))
T.assert(accounts.apply_named("work") == 2, "-a work should match claude and codex")
T.assert(vim.env.CLAUDE_CONFIG_DIR == home .. "/.claude-work" and vim.env.CODEX_HOME == home .. "/.codex-work",
  "apply_named did not set both env vars")
T.assert(accounts.arg(accounts.current("claude")) == "work", "arg of a named folder should be its name")
T.assert(accounts.apply_named("nope") == 0, "unknown -a name matched")
T.assert(accounts.apply_named("default") == 2 and vim.env.CLAUDE_CONFIG_DIR == nil and vim.env.CODEX_HOME == nil,
  "-a default should unset both")
T.pass("accounts: provider table covers codex; -a NAME applies to every provider that has it")

-- 1c. Restart hand-off: every provider's account, the override replacing its own
local lines = accounts.env_lines(accounts.find("claude", "work"))
T.assert(vim.deep_equal(lines, { "CLAUDE_CONFIG_DIR=" .. home .. "/.claude-work", "CODEX_HOME=", "HELLION_ACCOUNT=" }),
  "env_lines: " .. vim.inspect(lines))
T.pass("accounts: restart hands over each provider's account and clears -a")

-- 2. Statusline shows default account email
local S = T.start_hellion(root)
local tw, tb = T.win("Hellion transcript")
local cw, cb = T.win("Hellion compose")
T.assert(tw and tb and cw and cb, "windows not ready")
T.wait(5000, function() return S.acp and S.acp.session_id ~= nil end, "acp session_id")

local function rule()
  return vim.api.nvim_eval_statusline(vim.wo[S.win].statusline, { winid = S.win, maxwidth = 9999 }).str
end

T.wait(2000, function() return rule():find("alice@example.com", 1, true) ~= nil end,
  "default account email on statusline: " .. rule())
T.pass("statusline: shows connected default account email")

-- 3. Switching CLAUDE_CONFIG_DIR updates statusline to named account + email
vim.env.CLAUDE_CONFIG_DIR = home .. "/.claude-work"
S.set_status({})
T.wait(2000, function() return rule():find("work (alice@corp.io)", 1, true) ~= nil end,
  "work account on statusline: " .. rule())
T.pass("statusline: shows named account and email for CLAUDE_CONFIG_DIR")

-- 4. Mid-chat /account switch invokes S.reload with target config_dir
local reloaded_with = nil
S.reload = function(ropts) reloaded_with = ropts end
vim.api.nvim_buf_set_lines(cb, 0, -1, false, { "/account default" })
S.send()
T.wait(2000, function() return reloaded_with ~= nil end, "reload triggered by /account default")
T.assert(reloaded_with.account and reloaded_with.account.is_default and reloaded_with.account.provider == "claude",
  "expected the default claude account, got: " .. vim.inspect(reloaded_with))
T.pass("/account default: triggers mid-chat reload to default account")

-- 5. /account opens inline picker with both accounts
vim.api.nvim_buf_set_lines(cb, 0, -1, false, { "/account" })
S.send()
T.wait(2000, function() return S.panel and S.panel.title == "Account (claude)" end, "account picker opened")
T.assert(#S.panel.items == 2, "picker should list 2 accounts, got " .. #S.panel.items)
require("hellion.picker").close(S)
T.pass("/account: opens inline picker listing discovered Claude accounts")

-- 6. <leader>ad Settings menu includes Account
S.driver_actions.dialog()
T.wait(2000, function() return S.panel and S.panel.title == "Settings" end, "settings menu opened")
local has_acct = false
for _, item in ipairs(S.panel.items) do
  if item.label == "Account" and (item.desc or ""):find("work", 1, true) then has_acct = true end
end
T.assert(has_acct, "Settings menu missing Account row: " .. vim.inspect(S.panel.items))
require("hellion.picker").close(S)
T.pass("settings menu: includes Account entry with current connected account")

T.done()

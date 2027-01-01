-- The agents Hellion knows: their commands, and what their processes get besides.
local accounts = require("hellion.accounts")
local M = { LIST = { { "claude", "Claude Code via ACP" }, { "agy", "Antigravity via ACP" }, { "codex", "Codex via ACP" } } }

-- as the daemon reads them
function M.commands(root)
  return {
    claude = { command = { "node", root .. "/adapters/claude/hellion-claude-acp.mjs" } },
    agy = { command = { "agy", "acp" } },
    codex = { command = { "codex-acp" } },
    fake = { command = { "python3", root .. "/tests/fake/acp_agent.py" } },
  }
end

-- The daemon may have been started from anywhere: who the agent is logged in as is said each time (folder: see accounts.lua;
-- nil: the usual one), and that it is in no herdr pane, for which it would speak.
local HERDR = { "HERDR_ENV", "HERDR_PANE_ID", "HERDR_TAB_ID", "HERDR_WORKSPACE_ID", "HERDR_SOCKET_PATH" }
function M.env(provider, folder)
  local env = {}
  for _, k in ipairs(HERDR) do env[k] = vim.NIL end
  local a = accounts.providers[provider]
  if a then env[a.env] = folder or vim.NIL end
  return env
end
function M.account(provider) local a = accounts.current(provider) return a and a.config_dir end
-- the accounts an agent can run as, for one that runs in such an env: { { name, about, label, folder = nil for the usual one, current }, … }
function M.accounts(provider, env)
  local now = M.folder(provider, env)
  return vim.tbl_map(function(a)
    return { name = a.name, about = accounts.describe(a), label = accounts.label(a) or a.name, folder = a.config_dir, current = (a.config_dir or "") == (now or "") }
  end, accounts.list(provider))
end
-- the one it runs as, as ui/bar.lua wants it; nil when there is nothing to tell apart
function M.who(provider, env)
  local now = M.folder(provider, env) or ""
  for _, a in ipairs(accounts.list(provider)) do
    if (a.config_dir or "") == now then return accounts.visible(a) and { name = a.name, short = accounts.short(a), email = a.email, usual = a.is_default } or nil end
  end
end
-- the account folder in such an env, as a session keeps it
function M.folder(provider, env) local a = accounts.providers[provider] return a and env and env[a.env] end
return M

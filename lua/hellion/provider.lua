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
-- the account folder in such an env, as a session keeps it
function M.folder(provider, env) local a = accounts.providers[provider] return a and env and env[a.env] end
return M

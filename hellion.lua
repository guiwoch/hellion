-- Hellion Neovim entrypoint: `nvim -n -c "luafile hellion.lua" hellion`, as
-- hellion.sh runs it (the launcher, or straight into a session).
local self_path = vim.uv.fs_realpath(debug.getinfo(1, "S").source:sub(2))
local root = vim.fs.dirname(self_path)
package.path = root .. "/lua/?.lua;" .. root .. "/lua/?/init.lua;" .. package.path

local function acp_cmd_for(provider)
  -- HELLION_<PROVIDER>_CMD replaces a provider's command (the end-to-end tests
  -- point claude at the fake agent this way).
  local override = vim.env["HELLION_" .. provider:upper() .. "_CMD"]
  if override and override ~= "" then return vim.split(override, "%s+", { trimempty = true }) end
  if provider == "claude" then return { "node", root .. "/adapters/claude/hellion-claude-acp.mjs" }
  elseif provider == "agy" then return { "agy", "acp" }
  elseif provider == "codex" then return { "codex-acp" }
  else return vim.split(provider, "%s+", { trimempty = true }) end
end

-- the user's config, applied in place whenever it changes (hellion/config.lua)
require("hellion.config").setup()

-- `hellion -a NAME`: each provider with that account starts on it; none has
-- it, Hellion stops and hellion.sh prints why.
local accounts = require("hellion.accounts")
local want = vim.env.HELLION_ACCOUNT
if want and want ~= "" then
  vim.env.HELLION_ACCOUNT = nil
  if accounts.apply_named(want) == 0 then
    local resume = vim.env.HELLION_RESUME
    local msg = "hellion: no provider has an account '" .. want .. "' (try 'default', or NAME for ~/.claude-NAME)"
    if resume and resume ~= "" then vim.fn.writefile({ msg }, resume .. ".err") end
    vim.cmd("cquit! 2")
    return
  end
end

-- the launcher's title until a session names it, and Hellion with the
-- programs around it (lua/hellion/integrations/)
require("hellion.title").set()
require("hellion.integrations").load()

if vim.env.HELLION_LAUNCH == "1" then
  require("hellion.sessions").open({
    standalone = true,
    root = root,
    cwd = vim.env.HELLION_CWD or vim.fn.getcwd(),
    on_open = function(choice)
      vim.env.HELLION_LAUNCH = nil
      if choice.account then accounts.apply(choice.account) end
      vim.env.HELLION_SESSION_ID = choice.mode == "resume" and (choice.id or "") or ""
      vim.env.HELLION_PENDING_AREA = choice.area or ""
      vim.env.HELLION_ACP_LABEL = choice.provider
      vim.env.HELLION_CWD = choice.cwd
      require("hellion").start({
        root = root,
        agent = "acp",
        acp_cmd = acp_cmd_for(choice.provider),
        acp_label = choice.provider,
        cwd = choice.cwd,
      })
    end,
  })
else
  require("hellion").start({ root = root })
end

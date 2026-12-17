-- Per-provider default settings persist across new sessions (e.g. agy's
-- thought_level, which agy acp otherwise resets to high on every session/new).
local root = vim.env.HELLION_ROOT
vim.env.FAKE_PROFILE = "agy"

local T = dofile(root .. "/tests/lib.lua")
local S = T.start_hellion(root)

local tw, tb = T.win("Hellion transcript")
local cw, cb = T.win("Hellion compose")
T.assert(tw and tb and cw and cb, "windows not ready")
T.wait(5000, function() return S.acp and S.acp.session_id ~= nil end, "agy session_id")

-- Fake agy starts on thought_level=high
T.assert(S.acp.config.effort and S.acp.config.effort.id == "thought_level"
  and S.acp.config.effort.currentValue == "high",
  "expected initial agy thought_level=high, got: " .. vim.inspect(S.acp.config.effort))

-- Change effort to medium via /effort
vim.api.nvim_buf_set_lines(cb, 0, -1, false, { "/effort medium" })
S.send()
T.wait(3000, function()
  return S.acp.config.effort and S.acp.config.effort.currentValue == "medium"
end, "effort changed to medium")
T.pass("agy: /effort medium updated thought_level")

-- Start a fresh session via /clear; fake agy replies with high again,
-- and Hellion should automatically apply the saved default (medium).
local first_sid = S.acp.session_id
vim.api.nvim_buf_set_lines(cb, 0, -1, false, { "/clear" })
S.send()
T.wait(4000, function()
  return S.acp.session_id ~= first_sid
    and S.acp.config.effort and S.acp.config.effort.currentValue == "medium"
end, "new session restored saved effort=medium")

T.pass("agy: new session automatically applies saved thought_level=medium")
T.done()

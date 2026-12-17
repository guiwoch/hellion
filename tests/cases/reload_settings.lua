-- Settings persistence across hot reload: saved configOptions (model, effort /
-- thought_level, etc.) are restored automatically after session/load even when
-- the newly spawned ACP agent starts at its defaults.
local root = vim.env.HELLION_ROOT
local fake = vim.env.HELLION_FAKE
local resume = fake .. "/resume"
vim.env.HELLION_RESUME = resume
vim.fn.writefile({ vim.json.encode({ config = { model = "haiku", effort = "high" } }) }, resume .. ".settings")

local T = dofile(root .. "/tests/lib.lua")
local S = T.start_hellion(root)

local tw, tb = T.win("Hellion transcript")
T.assert(tw and tb, "windows not ready")
T.wait(5000, function() return S.acp and S.acp.session_id ~= nil end, "acp session_id")

-- The fake starts on model=opus, effort=medium; reload should restore haiku + high
T.wait(4000, function()
  return S.acp.config.model and S.acp.config.model.currentValue == "haiku"
    and S.acp.config.effort and S.acp.config.effort.currentValue == "high"
end, "restored model and effort")

T.assert(not vim.uv.fs_stat(resume .. ".settings"), "settings file should be removed after restore")

local set_calls = {}
for l in T.read_file(fake .. "/acp.log"):gmatch("[^\n]+") do
  local ok, o = pcall(vim.json.decode, l)
  if ok and o.method == "session/set_config_option" then
    set_calls[#set_calls + 1] = o.params.configId .. "=" .. tostring(o.params.value)
  end
end
T.assert(#set_calls == 2 and set_calls[1] == "model=haiku" and set_calls[2] == "effort=high",
  "expected model restored before effort, got: " .. vim.inspect(set_calls))

local st = S.driver.settings_state(S)
T.assert(st and st.config and st.config.model == "haiku" and st.config.effort == "high",
  "settings_state should snapshot current config: " .. vim.inspect(st))

T.pass("reload: restores saved model and effort in order and clears the temp file")
T.done()

-- The variables of a herdr pane that was closed since: herdr answers that
-- there is no such pane, or doesn't answer at all. Neither shows that Hellion
-- is in it, so it reports nothing and its provider gets none of them.
local root = vim.env.HELLION_ROOT
vim.env.HERDR_ENV, vim.env.HERDR_PANE_ID, vim.env.HERDR_SOCKET_PATH = "1", "w1:p1", "/tmp/fake-herdr.sock"
vim.env.HERDR_TAB_ID, vim.env.HERDR_WORKSPACE_ID = "w1:t1", "w1"
local T = dofile(root .. "/tests/lib.lua")
local fake = vim.env.HELLION_FAKE
package.path = root .. "/lua/?.lua;" .. root .. "/lua/?/init.lua;" .. package.path
local events = require("hellion.events")
local answer = fake .. "/herdr-pane-process-info.json"
local KEYS = { "HERDR_ENV", "HERDR_PANE_ID", "HERDR_TAB_ID", "HERDR_WORKSPACE_ID", "HERDR_SOCKET_PATH" }

for what, text in pairs({
  ["a closed pane"] = '{"error":{"code":"pane_not_found","message":"pane not found"},"id":"cli:pane:process_info"}',
  ["no answer"] = "",
}) do
  vim.fn.writefile({ text }, answer)
  events.on_ = {}
  package.loaded["hellion.integrations.herdr"] = nil
  require("hellion.integrations").load()
  events.emit("state", "working")
  events.emit("session", "some-session", "fake-acp")
  events.emit("title", "A title")
  vim.wait(300)
  local log = T.read_file(fake .. "/herdr.log") or ""
  T.assert(log:find("process-info", 1, true), what .. ": herdr was not asked about the pane")
  T.assert(not log:find("report", 1, true) and not log:find("rename", 1, true),
    what .. ": Hellion spoke for the pane:\n" .. log)
  local env = events.filter("provider_env", vim.fn.environ())
  for _, k in ipairs(KEYS) do T.assert(env[k] == nil, what .. ": the provider got " .. k) end
  T.pass(what .. ": Hellion stays out of herdr, and so does its provider")
end
T.done()

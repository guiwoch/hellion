-- A herdr pane's variables, inherited by a Hellion that isn't in that pane
-- (the Herdr app opened from a herdr pane hands them to every terminal it
-- opens): Hellion must not speak for the pane, nor let its provider's herdr
-- hooks do it.
local root = vim.env.HELLION_ROOT
vim.env.HERDR_ENV, vim.env.HERDR_PANE_ID, vim.env.HERDR_SOCKET_PATH = "1", "w1:p1", "/tmp/fake-herdr.sock"
vim.env.HERDR_TAB_ID, vim.env.HERDR_WORKSPACE_ID = "w1:t1", "w1"
local T = dofile(root .. "/tests/lib.lua")
local fake = vim.env.HELLION_FAKE
package.path = root .. "/lua/?.lua;" .. root .. "/lua/?/init.lua;" .. package.path
-- herdr says the pane's shell is a process Hellion doesn't run under
vim.fn.writefile({ vim.json.encode({ result = { process_info = { pane_id = "w1:p1", shell_pid = 999999 } } }) },
  fake .. "/herdr-pane-process-info.json")
require("hellion.integrations").load()
local S = T.start_hellion(root)
T.wait(5000, function() return S.acp and S.acp.session_id ~= nil end, "acp session_id")
vim.wait(300)
local log = T.read_file(fake .. "/herdr.log") or ""
T.assert(not log:find("report", 1, true), "Hellion reported for a pane it isn't in:\n" .. log)
T.assert(not log:find("rename", 1, true), "Hellion renamed the tab of a pane it isn't in")
T.pass("Hellion does not speak for a herdr pane it only inherited")
local env = vim.json.decode(T.read_file(fake .. "/env.json"))
for _, k in ipairs({ "HERDR_ENV", "HERDR_PANE_ID", "HERDR_TAB_ID", "HERDR_WORKSPACE_ID", "HERDR_SOCKET_PATH" }) do
  T.assert(env[k] == nil, "the provider got " .. k .. " (its herdr hooks would claim that pane)")
end
T.pass("the provider runs without that pane's herdr context")
T.done()

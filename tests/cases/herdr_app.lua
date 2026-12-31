-- In the Herdr app (a herdr-core terminal), Hellion is an agent by OSC 7501
-- reports (lua/hellion/integrations/herdr_app.lua): its state, as
-- hellion-<provider>, the session's title in base64, `done` when a turn
-- ends, and `state=clear` on exit.
local root = vim.env.HELLION_ROOT
vim.env.FAKE_PROFILE = "agy" -- (its prompts answer "Got: <text>"; "title" names the session)
vim.env.HC_TERMINAL_SOCKET = "/tmp/fake-hc.sock"
local T = dofile(root .. "/tests/lib.lua")
local api = vim.api
package.path = root .. "/lua/?.lua;" .. root .. "/lua/?/init.lua;" .. package.path
-- (headless there's no UI: catch what would go to the terminal)
local sent = {}
api.nvim_ui_send = function(s) sent[#sent + 1] = s:match("^\027%]7501;(.*)\027\\$") or ("raw:" .. s) end
local function last() return sent[#sent] or "" end
local function seen(pat) for _, s in ipairs(sent) do if s:find(pat) then return true end end end
require("hellion.integrations").load()
T.assert(last():find("^state=idle:app=hellion"), "no idle report at start: " .. last())
local S = T.start_hellion(root)
local cw, cb = T.win("Hellion compose")
T.wait(5000, function() return S.acp and S.acp.session_id ~= nil end, "acp session_id")
T.pass("Hellion reports itself to the Herdr app at start")

api.nvim_set_current_win(cw)
api.nvim_buf_set_lines(cb, 0, -1, false, { "set the title please" })
S.send()
T.wait(3000, function() return seen("^state=working:app=hellion%-fake%-acp") end, "working as hellion-fake-acp")
T.wait(5000, function() return last():find("^state=done:app=hellion%-fake%-acp") end, "done at the turn's end")
T.pass("a turn goes out as working, then done, as hellion-<provider>")
local b64 = vim.base64.encode("The agent's title")
T.wait(2000, function() return seen(":title=" .. vim.pesc(b64)) end, "the session's title in base64")
T.pass("the session's title goes with it, in base64")
for _, s in ipairs(sent) do T.assert(not s:find("^raw:"), "something else went to the terminal: " .. s) end

local n = #sent
vim.api.nvim_exec_autocmds("VimLeavePre", {})
T.assert(sent[n + 1] == "state=clear", "no clear on exit: " .. tostring(sent[n + 1]))
T.pass("Hellion clears its status on exit")
T.done()

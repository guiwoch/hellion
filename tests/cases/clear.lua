-- /clear starts a new session in the same viewer (the agents refuse it over
-- ACP), and the launcher leaves the window's line numbers alone.
local root = vim.env.HELLION_ROOT
vim.env.FAKE_PROFILE = "agy" -- (its prompts answer "Got: <text>")
local T = dofile(root .. "/tests/lib.lua")
local api = vim.api

-- 1. /clear: a new session, the history gone
local S = T.start_hellion(root)
local tw, tb = T.win("Hellion transcript")
local cw, cb = T.win("Hellion compose")
T.assert(tw and tb and cw and cb, "windows not ready")
T.wait(5000, function() return S.acp and S.acp.session_id ~= nil end, "acp session_id")
local first = S.acp.session_id

api.nvim_buf_set_lines(cb, 0, -1, false, { "remember this" })
S.send()
T.wait(3000, function() return S.effective() == "idle" and T.find_line(tb, "Got: remember this") ~= nil end, "turn")

api.nvim_buf_set_lines(cb, 0, -1, false, { "/clear" })
S.send()
T.wait(3000, function() return S.acp.session_id and S.acp.session_id ~= first end, "new session after /clear")
T.wait(2000, function() return T.find_line(tb, "remember this") == nil end, "history cleared")
T.assert(T.find_line(tb, "Got: /clear") == nil, "/clear was sent to the agent as a prompt")
T.pass("/clear starts a new session and clears the history")

api.nvim_buf_set_lines(cb, 0, -1, false, { "after clear" })
S.send()
T.wait(3000, function() return T.find_line(tb, "Got: after clear") ~= nil end, "turn in the new session")
T.pass("the new session takes prompts")

-- 2. The launcher's window options stay with its own buffer
package.path = root .. "/lua/?.lua;" .. root .. "/lua/?/init.lua;" .. package.path
vim.env.HELLION_NO_AGY = "1"
vim.o.number, vim.o.relativenumber = true, true
vim.cmd("tabnew")
local win = api.nvim_get_current_win()
local before = api.nvim_win_get_buf(win)
local closed = false
local ST = require("hellion.sessions").open({ root = root, win = win, cwd = "/tmp",
  on_open = function() end, on_close = function() closed = true end })
T.assert(not vim.wo[win].number and not vim.wo[win].relativenumber, "the launcher should hide line numbers")
local fresh = api.nvim_create_buf(false, true)
api.nvim_win_set_buf(win, fresh)
T.assert(vim.wo[win].number and vim.wo[win].relativenumber,
  "a buffer shown after the launcher lost its line numbers")
api.nvim_win_set_buf(win, before)
T.assert(vim.wo[win].number and vim.wo[win].relativenumber,
  "the buffer from before the launcher lost its line numbers")
T.pass("the launcher leaves the window's line numbers alone")

T.done()

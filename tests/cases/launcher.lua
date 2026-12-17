-- Starting a session from the launcher: the launcher's buffer wipes itself
-- once hidden, so the viewer must not delete it again (E5108 Invalid buffer id).
local root = vim.env.HELLION_ROOT
local T = dofile(root .. "/tests/lib.lua")

local launcher = vim.api.nvim_create_buf(false, true)
vim.api.nvim_win_set_buf(0, launcher)
vim.bo[launcher].bufhidden = "wipe"

local ok, err = pcall(T.start_hellion, root)
T.assert(ok, "start from the launcher's buffer failed: " .. tostring(err))
T.assert(T.win("Hellion transcript"), "transcript window missing after start from the launcher")
T.pass("acp: a session starts from the launcher's self-wiping buffer")
T.done()

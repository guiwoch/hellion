-- The user's config (~/.config/hellion/init.lua) applies in place when it
-- changes; a broken one keeps the values in use; core code is not watched.
local root = vim.env.HELLION_ROOT
local dir = vim.env.XDG_CONFIG_HOME .. "/hellion"
vim.fn.mkdir(dir, "p")
local path = dir .. "/init.lua"
vim.fn.writefile({ 'return { palette = { yellow = "#112233" } }' }, path)

-- (a resume file turns on the reload path, as hellion.sh does)
vim.env.HELLION_RESUME = vim.env.HELLION_FAKE .. "/resume"
local T = dofile(root .. "/tests/lib.lua")
package.path = root .. "/lua/?.lua;" .. root .. "/lua/?/init.lua;" .. package.path
local config = require("hellion.config")
config.setup()
local S = T.start_hellion(root)
T.assert(T.win("Hellion transcript"), "windows not ready")

local function fg(name) return vim.api.nvim_get_hl(0, { name = name }).fg end
T.assert(fg("HellionHeading") == 0x112233, "palette not applied at start: " .. tostring(fg("HellionHeading")))
T.pass("config: palette applied at start")

-- with no max_width, text fills the window
local render = require("hellion.render")
local info = vim.fn.getwininfo(S.win)[1]
local full = info.width - info.textoff - 3
T.assert(full > 100, "window too narrow to tell: " .. full)
T.assert(render.text_width(S) == full, "text should fill the window: " .. render.text_width(S) .. " of " .. full)
T.pass("config: no width cap by default")

-- an edit applies without a restart (written the way editors save: a new file)
vim.fn.writefile({ 'return { palette = { yellow = "#445566" },',
  '  highlights = { HellionCode = { fg = "#abcdef" } }, max_width = 77 }' }, path .. ".tmp")
vim.uv.fs_rename(path .. ".tmp", path)
T.wait(3000, function() return fg("HellionHeading") == 0x445566 end, "palette reloaded")
T.assert(fg("HellionCode") == 0xabcdef, "highlights override not applied")
T.assert(require("hellion.markdown").MAX_WIDTH == 77 and render.text_width(S) == 77, "max_width not applied")
T.pass("config: a change applies in place")

-- a broken config keeps what is in use
local notified
local notify = vim.notify
vim.notify = function(msg) notified = msg end
vim.fn.writefile({ "return { max_width = 'wide' }" }, path)
T.wait(3000, function() return notified ~= nil end, "error reported")
vim.notify = notify
T.assert(notified:find("max_width"), "error should name the key: " .. tostring(notified))
T.assert(fg("HellionHeading") == 0x445566 and require("hellion.markdown").MAX_WIDTH == 77,
  "broken config should keep the values in use")
T.pass("config: a broken config is reported and ignored")

-- core code changes no longer restart the session
local f = root .. "/lua/hellion/status.lua"
vim.uv.fs_utime(f, os.time(), os.time())
vim.wait(800)
T.assert(vim.v.exiting == vim.NIL, "touching core code should not restart")
T.pass("config: core code is not watched")
T.done()

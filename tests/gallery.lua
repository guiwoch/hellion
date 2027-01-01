-- A scene of the gallery plays to its end, ten times as fast.   nvim --clean --headless -l tests/gallery.lua SCENE
local root = vim.fn.getcwd()
vim.opt.rtp:prepend(root)
local engine = vim.env.HELLION_ENGINE or (root .. "/engine")
package.path = engine .. "/lua/?.lua;" .. engine .. "/lua/?/init.lua;" .. package.path
vim.o.termguicolors, vim.o.lines, vim.o.columns = true, 40, 100
require("hellion.markdown").highlights()
local gallery, at = require("hellion.gallery"), tonumber(arg[1])
gallery.PACE = 0.1
local g = gallery.start()
assert(gallery.scenes[at] and (at < 7 or #gallery.scenes == 7), "tests/ui.sh names every scene by its number")
g:play(at)
local ended = vim.wait(20000, function() return g.failed or coroutine.status(g.run) == "dead" end, 10)
vim.wait(300)
local why = g.failed or not ended and "it has no end" or g.talk.doc.refused and vim.inspect(g.talk.doc.refused[1])
if why then print(("FAIL gallery, %s: %s"):format(gallery.scenes[at].name, why)) os.exit(1) end
print("ok   gallery: " .. gallery.scenes[at].name)
os.exit(0)

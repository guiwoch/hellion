-- Hellion's own nvim: where things are, then lua/hellion/setup. Started by hellion-next with --clean, so nothing else is read.
local here = vim.fs.dirname(vim.uv.fs_realpath(debug.getinfo(1, "S").source:sub(2)))
local root = vim.fs.dirname(here)
local engine = vim.env.HELLION_ENGINE or vim.fs.joinpath(vim.fs.dirname(root), "engine")
local xdg = vim.env.XDG_DATA_HOME
local data = (xdg and xdg ~= "" and xdg or vim.env.HOME .. "/.local/share") .. "/hellion"
vim.opt.rtp:prepend({ here, root, engine, data })
vim.opt.packpath:prepend(here)
require("hellion.setup").start(root)

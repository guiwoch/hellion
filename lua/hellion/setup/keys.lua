-- Keys that are everywhere. What belongs to a conversation or the box is theirs (ui/window.lua, ui/box.lua, app.lua).
local help = require("hellion.setup.help")
return function()
  vim.g.mapleader, vim.g.maplocalleader = " ", "\\"
  local map = vim.keymap.set
  local function splits(dir) return function() require("smart-splits")["move_cursor_" .. dir]() end end
  map("n", "<C-h>", splits("left"), { desc = "Go left: window or pane" })
  map("n", "<C-j>", splits("down"), { desc = "Go down: window or pane" })
  map("n", "<C-k>", splits("up"), { desc = "Go up: window or pane" })
  map("n", "<C-l>", splits("right"), { desc = "Go right: window or pane" })
  map({ "n", "x", "o" }, "gh", function() require("flash").jump() end, { desc = "Jump to what you type" })
  for lhs, rhs in pairs({ j = "gj", ["<Down>"] = "gj", k = "gk", ["<Up>"] = "gk" }) do
    map({ "n", "x" }, lhs, ("v:count == 0 ? '%s' : '%s'"):format(rhs, rhs:sub(2)), { expr = true, silent = true })
  end
  map({ "n", "x", "o" }, "n", "'Nn'[v:searchforward]", { expr = true, desc = "Next found" })
  map({ "n", "x", "o" }, "N", "'nN'[v:searchforward]", { expr = true, desc = "Found before" })
  map({ "i", "n" }, "<Esc>", "<Cmd>nohlsearch<CR><Esc>", { desc = "Escape, and no marks of a search" })
  for _, x in ipairs({ ",", ".", ";" }) do map("i", x, x .. "<C-g>u") end -- (undone up to here, not the whole)
  map("n", "<leader>j", function() if vim.bo.modifiable then vim.cmd("m .+1 | normal! ==") end end, { desc = "Move line down" })
  map("n", "<leader>k", function() if vim.bo.modifiable then vim.cmd("m .-2 | normal! ==") end end, { desc = "Move line up" })
  map("x", "<leader>j", ":m '>+1<CR>gv=gv", { desc = "Move selection down", silent = true })
  map("x", "<leader>k", ":m '<-2<CR>gv=gv", { desc = "Move selection up", silent = true })
  map("n", "<leader>qq", "<Cmd>qa<CR>", { desc = "Leave Hellion" })
  for lhs, dir in pairs({ ["<C-d>"] = 1, ["<C-u>"] = -1 }) do
    map("n", lhs, function() require("hellion.setup.scroll")(dir) end, { desc = dir > 0 and "Half a window down" or "Half a window up" })
  end
  for _, dir in ipairs({ "ScrollLeft", "ScrollRight" }) do -- (a finger not quite straight on the trackpad)
    for _, n in ipairs({ "", "2-", "3-", "4-" }) do map({ "", "i" }, "<" .. n .. dir .. ">", "<Nop>") end
  end
  help.on("<leader>")
end

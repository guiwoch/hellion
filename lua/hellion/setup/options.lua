-- What nvim is set to here. Numbers, the cursor's line and the like are part of how a conversation looks.
return function()
  for k, v in pairs({
    termguicolors = true, title = true, mouse = "a", confirm = true,
    -- a window: set for all, a conversation or a box sets what it wants differently
    number = true, relativenumber = true, cursorline = true, signcolumn = "yes",
    -- (two cells before and two after the number, where signs would be)
    statuscolumn = "  %=%{v:virtnum != 0 ? '' : printf('%2d', v:relnum == 0 ? v:lnum : v:relnum)}   ",
    wrap = false, linebreak = true, smoothscroll = true, scrolloff = 4, sidescrolloff = 8,
    fillchars = "stl:─,stlnc:─,eob: ,fold: ", splitbelow = true, splitright = true, splitkeep = "screen", winminwidth = 5,
    laststatus = 0, ruler = false, showmode = true, showcmd = true, cmdheight = 1, pumheight = 10, pumblend = 10, wildmode = "longest:full,full",
    -- typing and searching
    expandtab = true, tabstop = 4, softtabstop = 4, shiftwidth = 4, shiftround = true, smartindent = true, virtualedit = "block",
    ignorecase = true, smartcase = true, completeopt = "menu,menuone,noselect", jumpoptions = "view",
    timeoutlen = 300, updatetime = 50, undolevels = 10000,
    -- what is copied here is meant for elsewhere
    clipboard = "unnamedplus",
    swapfile = false, shada = "", modeline = false,
  }) do vim.o[k] = v end
  vim.opt.shortmess:append("WIcC")
  vim.opt.formatoptions = "jcroqlnt"
  vim.api.nvim_create_autocmd("TextYankPost", { callback = function() vim.hl.on_yank() end })
end

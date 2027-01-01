-- The few plugins Hellion has, from nvim/pack: colours, jumping, brackets, going from pane to pane.
local function pairs_()
  local p = require("mini.pairs")
  p.setup({ modes = { insert = true, command = true, terminal = false } })
  -- (letters typed fast are put in by the handful, and the line a bracket looks at is then an old one; not when somebody waits for each)
  vim.api.nvim_create_autocmd("InsertCharPre", { callback = function() end })
  local open = p.open
  -- not before a word, not in a string, not where a closing one waits for it; three ` make a block
  p.open = function(pair, around)
    if vim.fn.getcmdline() ~= "" then return open(pair, around) end
    local o, c = pair:sub(1, 1), pair:sub(2, 2)
    local line, at = vim.api.nvim_get_current_line(), vim.api.nvim_win_get_cursor(0)
    local nxt = line:sub(at[2] + 1, at[2] + 1)
    if nxt:match([=[[%w%%%'%[%"%.%`%$]]=]) then return o end
    local ok, captures = pcall(vim.treesitter.get_captures_at_pos, 0, at[1] - 1, math.max(at[2] - 1, 0))
    for _, x in ipairs(ok and captures or {}) do if x.capture == "string" then return o end end
    if nxt == c and c ~= o then
      local _, opened = line:gsub(vim.pesc(o), "")
      local _, closed = line:gsub(vim.pesc(c), "")
      if closed > opened then return o end
    end
    return open(pair, around)
  end
end

return function()
  -- who is around this nvim: tmux first, it may itself be in a Herdr pane
  local function set(k) return (vim.env[k] or "") ~= "" end
  vim.g.smart_splits_multiplexer_integration = set("TMUX") and "tmux" or set("HERDR_ENV") and "herdr" or false
  for _, name in ipairs({ "gruber-darker", "flash", "mini.pairs", "smart-splits" }) do vim.cmd.packadd(name) end
  vim.cmd.colorscheme("gruber-darker")
  require("smart-splits").setup({ at_edge = "stop" })
  require("flash").setup({ modes = { char = { enabled = false }, search = { enabled = false } } })
  pairs_()
end

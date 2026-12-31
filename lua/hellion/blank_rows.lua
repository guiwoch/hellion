-- The transcript's blank rows hold a space, which puts the cursor in the text's
-- column (see tree.decorate). Here they still act as empty lines: { and } stop
-- on them, and yanks leave the space out.
local api = vim.api
local M = {}

-- The row { (dir -1) or } (dir 1) goes to from row l, and whether it is a
-- blank one (the first or last row, for want of any, may not be). nil when the
-- rows end before the count does.
local function target(buf, l, dir, count)
  local lines = api.nvim_buf_get_lines(buf, 0, -1, false)
  local function blank(i) return not lines[i]:find("%S") end
  for n = 1, count do
    while lines[l] and blank(l) do l = l + dir end
    while lines[l] and not blank(l) do l = l + dir end
    if not lines[l] then
      if n < count then return nil end
      l = dir > 0 and #lines or 1
      return l, blank(l)
    end
  end
  return l, true
end

local function paragraph(buf, dir)
  local l, blank = target(buf, api.nvim_win_get_cursor(0)[1], dir, vim.v.count1)
  if not l then -- (as nvim does: no move, and no operator)
    if api.nvim_get_mode().mode:sub(1, 2) == "no" then api.nvim_feedkeys("\27", "nix", false) end
    return
  end
  local col = 0
  if dir > 0 and not blank then
    -- the end of the last row, that character included for an operator
    if api.nvim_get_mode().mode:sub(1, 2) == "no" then vim.cmd("normal! v") end
    col = #api.nvim_buf_get_lines(buf, l - 1, l, false)[1]
  end
  vim.cmd("normal! m'")
  api.nvim_win_set_cursor(0, { l, col })
end

function M.setup(buf)
  for lhs, dir in pairs({ ["{"] = -1, ["}"] = 1 }) do
    vim.keymap.set({ "n", "x", "o" }, lhs, function() paragraph(buf, dir) end,
      { buffer = buf, nowait = true, desc = dir > 0 and "Next blank row" or "Previous blank row" })
  end
  api.nvim_create_autocmd("TextYankPost", {
    buffer = buf,
    callback = function()
      local ev = vim.v.event
      -- ("A adds to "a: all of it is written back)
      local lines = ev.regname:find("%u") and vim.fn.getreg(ev.regname:lower(), 1, true) or ev.regcontents
      local changed = false
      -- (spaces you picked within one row, or as a block, are yours)
      if ev.regtype:byte() == 22 or (ev.regtype == "v" and #lines == 1) then return end
      for i, line in ipairs(lines) do
        if line:find("^%s+$") then lines[i], changed = "", true end
      end
      if not changed then return end
      if ev.regname ~= "" then
        vim.fn.setreg(ev.regname:lower(), lines, ev.regtype)
        return -- (nothing: a true value, as setreg's 0 is, would remove the autocommand)
      end
      -- a plain yank is in the clipboard and in "0
      local clip = vim.o.clipboard
      if clip:find("unnamedplus", 1, true) then vim.fn.setreg("+", lines, ev.regtype) end
      if vim.list_contains(vim.split(clip, ","), "unnamed") then vim.fn.setreg("*", lines, ev.regtype) end
      vim.fn.setreg('"', lines, ev.regtype)
    end,
  })
end

return M

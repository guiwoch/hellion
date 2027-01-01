-- A key that begins others, and then nothing for a moment: what may follow is shown.
local api = vim.api
local M = { NAMES = { a = "this session", q = "leave" } }

-- what follows `prefix` here, and what each does: { { rest, says, group }, … }
function M.after(prefix)
  local raw, found, groups = vim.keycode(prefix), {}, {}
  for _, maps in ipairs({ api.nvim_buf_get_keymap(0, "n"), api.nvim_get_keymap("n") }) do
    for _, m in ipairs(maps) do
      local lhs = m.lhsraw
      if #lhs > #raw and vim.startswith(lhs, raw) then
        local rest = lhs:sub(#raw + 1)
        local key = vim.fn.keytrans(vim.fn.strcharpart(rest, 0, 1))
        if vim.fn.strchars(rest) > 1 then groups[key] = (groups[key] or 0) + 1
        elseif m.desc and not found[key] then found[key] = m.desc end
      end
    end
  end
  local out = {}
  for k, d in pairs(found) do out[#out + 1] = { k, d } end
  for k, n in pairs(groups) do if not found[k] then out[#out + 1] = { k, "+" .. (M.NAMES[k] or n .. " more"), true } end end
  table.sort(out, function(a, b) local x, y = a[1]:lower(), b[1]:lower() if x ~= y then return x < y end return a[1] > b[1] end)
  return out
end

function M.show(prefix)
  while true do
    local all = M.after(prefix)
    if #all == 0 then return end
    local buf, lines, wide = api.nvim_create_buf(false, true), {}, 0
    for i, x in ipairs(all) do lines[i] = ("  %s  %s  "):format(x[1], x[2]) wide = math.max(wide, api.nvim_strwidth(lines[i])) end
    api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    for i, x in ipairs(all) do
      vim.hl.range(buf, api.nvim_create_namespace("hellion.help"), "HellionHeading", { i - 1, 2 }, { i - 1, 2 + #x[1] })
      vim.hl.range(buf, api.nvim_create_namespace("hellion.help"), "HellionDim", { i - 1, 2 + #x[1] }, { i - 1, x[3] and #lines[i] or 2 + #x[1] })
    end
    local high = math.min(#lines, vim.o.lines - 4)
    local win = api.nvim_open_win(buf, false, { relative = "editor", anchor = "SE", row = vim.o.lines - 1, col = vim.o.columns, width = wide, height = high, style = "minimal", border = "rounded", title = " " .. prefix .. " ", focusable = false, zindex = 200 })
    vim.cmd.redraw()
    local ok, key = pcall(vim.fn.getcharstr)
    api.nvim_win_close(win, true)
    api.nvim_buf_delete(buf, { force = true })
    if not ok or key == "\27" then return end
    local lhs, more, matched = vim.keycode(prefix) .. key, false, false
    for _, x in ipairs(all) do
      if vim.keycode(x[1]) == key then
        if x[3] then more = true else matched = true end
      end
    end
    if not more then
      if matched then api.nvim_feedkeys(lhs, "m", false) end
      return
    end
    prefix = prefix .. vim.fn.keytrans(key)
  end
end

-- (nvim waits 'timeoutlen' for more before it takes the shorter key)
function M.on(prefix) vim.keymap.set("n", prefix, function() M.show(prefix) end, { desc = "What can follow" }) end
return M

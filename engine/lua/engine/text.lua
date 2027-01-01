-- The rows as text: what is copied from them, and { and }. A line that took several rows is copied as the one it was,
-- and the space an empty row holds for the cursor's sake (see flow.lua) isn't there.
local api = vim.api
local M = {}

-- rows as yanked -> lines. info(k): for the k-th row: join (nil, { sep, drop }, or {} for NOT), is_blank, full layout (if paced), row index in full
function M.lines(rows, info, expand)
  local out = {}
  local function put(s, j, blank)
    if j and not j[1] then return
    elseif j and #out > 0 then out[#out] = out[#out] .. j[1] .. (#s >= j[2] and s:sub(j[2] + 1) or "")
    else out[#out + 1] = (blank == nil and s:find("^%s+$") or blank and s == " ") and "" or s end
  end
  for k, s in ipairs(rows) do
    local j, blank, full, idx = info(k)
    if expand ~= false and full and idx then
      put(full.text[idx] or s, full.join and full.join[idx] or j, (full.text[idx] or "") == "")
      for r = idx + 1, full.n do put(full.text[r], full.join and full.join[r], full.text[r] == "") end
    else put(s, j, blank) end
  end
  return out
end

local function empty(buf, i) local s = api.nvim_buf_get_lines(buf, i - 1, i, false)[1] return s and not s:find("%S") end

-- the row { (dir -1) or } (dir 1) goes to from row l, and is it an empty one; nil when the rows end before the count
function M.paragraph(buf, l, dir, count)
  local last = api.nvim_buf_line_count(buf)
  for n = 1, count do
    while l >= 1 and l <= last and empty(buf, l) do l = l + dir end
    while l >= 1 and l <= last and not empty(buf, l) do l = l + dir end
    if l < 1 or l > last then
      if n < count then return nil end
      l = dir > 0 and last or 1
      return l, empty(buf, l)
    end
  end
  return l, true
end

-- join(row): see above, for a row of the buffer (0-based)
function M.attach(buf, join)
  for lhs, dir in pairs({ ["{"] = -1, ["}"] = 1 }) do
    vim.keymap.set({ "n", "x", "o" }, lhs, function()
      local waits = api.nvim_get_mode().mode:sub(1, 2) == "no"
      local l, blank = M.paragraph(buf, vim.fn.line("."), dir, vim.v.count1)
      if not l then if waits then api.nvim_feedkeys("\27", "nix", false) end return end
      local col = 0
      if dir > 0 and not blank then -- (the end of the last row, its last character too for what waits for a motion)
        if waits then api.nvim_feedkeys("v", "nx", false) end
        col = math.max(0, #api.nvim_buf_get_lines(buf, l - 1, l, false)[1])
      end
      vim.fn.setpos("''", vim.fn.getpos("."))
      vim.fn.cursor(l, col + 1)
    end, { buffer = buf, nowait = true })
  end
  api.nvim_create_autocmd("TextYankPost", { buffer = buf, callback = function()
    local e = vim.v.event
    if e.regtype:byte() == 22 or e.regtype == "v" and #e.regcontents == 1 then return end -- (a part of one row, or a block: as picked)
    if e.regname:find("%u") then return end -- (added to what is there already)
    local first = vim.fn.line("'[") - 1
    local lines = M.lines(e.regcontents, function(k) return join(first + k - 1) end, e.regtype == "V")
    if #lines == 0 then lines = { "" } end
    if vim.deep_equal(lines, e.regcontents) then return end
    if e.regname ~= "" then vim.fn.setreg(e.regname, lines, e.regtype) return end
    local clip = vim.split(vim.o.clipboard, ",")
    for name, reg in pairs({ unnamedplus = "+", unnamed = "*" }) do if vim.list_contains(clip, name) then vim.fn.setreg(reg, lines, e.regtype) end end
    vim.fn.setreg('"', lines, e.regtype)
  end })
end

return M

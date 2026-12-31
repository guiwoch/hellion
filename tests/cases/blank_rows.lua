-- The transcript's blank rows hold a space for the cursor's sake, and still act
-- as empty lines: { } and yanks do what nvim does on the same text with them empty.
local root = vim.env.HELLION_ROOT
local T = dofile(root .. "/tests/lib.lua")
local api = vim.api
local board = { {}, "v" }
local function copy(lines, kind) board = { lines, kind } end
local function paste() return board end
vim.g.clipboard = { name = "fake", copy = { ["+"] = copy, ["*"] = copy }, paste = { ["+"] = paste, ["*"] = paste } }

local S = T.start_hellion(root)
T.wait(5000, function() return S.acp and S.acp.session_id ~= nil end, "acp session_id")
local tw, tb = T.win("Hellion transcript")
for i, text in ipairs({ "first paragraph\n\nsecond paragraph", "another message" }) do
  S.compose_set(text)
  S.send()
  T.wait(5000, function()
    return T.text(tb):find(("Edited a.txt (turn %d)."):format(i), 1, true) ~= nil and S.effective() == "idle"
  end, "answer " .. i)
end
api.nvim_set_current_win(tw)
vim.cmd("stopinsert")

local lines = T.lines(tb)
local blanks = 0
for l, line in ipairs(lines) do
  T.assert(line ~= "", "row " .. l .. " is empty: the cursor falls to the margin")
  if not line:find("%S") then blanks = blanks + 1; lines[l] = "" end
end
T.assert(blanks >= 6, "blank rows to test on: " .. blanks)
T.pass("every blank row holds a space")

local ref = api.nvim_create_buf(false, true)
api.nvim_buf_set_lines(ref, 0, -1, false, lines)

-- What the keys do from row l: where the cursor goes and what was yanked.
local function try(buf, l, keys)
  api.nvim_win_set_buf(tw, buf)
  api.nvim_win_set_cursor(tw, { l, 0 })
  board = { {}, "v" }
  vim.fn.setreg("a", {})
  vim.fn.setreg("0", {})
  api.nvim_feedkeys(api.nvim_replace_termcodes(keys, true, false, true), "x", false)
  local pos = api.nvim_win_get_cursor(tw)
  local yanked = vim.fn.getreg("0", 1, true)
  -- (v ending on a blank row takes its space, not its line break as on an empty
  -- one, and alone it is a space you picked: the blank end is let pass)
  if keys:sub(1, 1) == "v" then
    while yanked[#yanked] and not yanked[#yanked]:find("%S") do yanked[#yanked] = nil end
  end
  return vim.inspect({ pos, board[1], vim.trim(board[2] or ""), vim.fn.getreg("a", 1, true), yanked })
end

vim.bo[tb].bufhidden = "hide"
-- (it feeds the digit again behind the keys already queued: "2}" would run as "}2")
vim.keymap.del("n", "2", { buffer = tb })
-- (while a script runs, as here, nvim holds back plain yanks to the clipboard:
-- they are compared in the registers, and the clipboard on its own below)
vim.o.clipboard = ""
for _, keys in ipairs({ "{", "}", "2}", "2{", "y}", "y{", "y2}", "y2{", "yy", "Vjjy", "v}y", "v{y", "vjjy", '"ayj', '"ayyj"Ayj', '"+yj' }) do
  local want, got = {}, {}
  for l = 1, #lines do want[l] = try(ref, l, keys) end
  for l = 1, #lines do got[l] = try(tb, l, keys) end
  for l = 1, #lines do
    T.assert(got[l] == want[l], ("%s from row %d (%q): got %s, nvim does %s"):format(keys, l, lines[l], got[l], want[l]))
  end
end
T.pass("{ } and yanks match nvim's on empty lines")

vim.o.clipboard = "unnamedplus"
local first_l
for l, line in ipairs(lines) do
  if line == "first paragraph" then first_l = l; break end
end
T.assert(first_l and first_l > 1, "first paragraph row not found")
try(tb, first_l - 1, "yj")
T.assert(vim.deep_equal(board[1], { "", "first paragraph", "" }), "the clipboard got " .. vim.inspect(board[1]))
T.pass("a plain yank reaches the clipboard without the space")
T.done()

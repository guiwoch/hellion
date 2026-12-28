-- The `anim work` demo turn, folded: the latest narration and its newest tools
-- under the header; a new step replaces the old one as a whole, fading; the
-- answer takes the last step's place. Opened, it is the whole history.
local root = vim.env.HELLION_ROOT
local T = dofile(root .. "/tests/lib.lua")
local S = T.start_hellion(root)
local tw, tb = T.win("Hellion transcript")
local cw, cb = T.win("Hellion compose")
T.assert(tw and tb and cw and cb, "windows not ready")
T.wait(5000, function() return S.acp and S.acp.session_id ~= nil end, "acp session_id")
local ONE, TWO, THREE = "Checking what is installed", "three versions behind", "Installed and the SDK"

local function swapping()
  for _, s in pairs(S.swaps or {}) do if s.t0 then return true end end
  return false
end
local function tools()
  local n = 0
  for _, m in pairs(S.marks) do
    if m.kind == "tool" and m.off == 0 and m.parent then n = n + 1 end
  end
  return n
end
-- the colour the text at a line really has
local function fg(l)
  local best, bp
  for _, e in ipairs(vim.api.nvim_buf_get_extmarks(tb, -1, { l - 1, 2 }, { l - 1, 2 }, { details = true, overlap = true })) do
    local h = e[4].hl_group and vim.api.nvim_get_hl(0, { name = e[4].hl_group, link = false })
    if h and h.fg and (not bp or e[4].priority >= bp) then best, bp = h.fg, e[4].priority end
  end
  return best
end

vim.api.nvim_buf_set_lines(cb, 0, -1, false, { "anim work" })
S.send()
local both, most, before, after, fades = false, 0, {}, {}, 0
T.wait(20000, function()
  local a, b = T.find_line(tb, ONE), T.find_line(tb, TWO)
  if a and b then both = true end
  if swapping() then
    if a and fg(a) then before[fg(a)] = true end
    if b and fg(b) then after[fg(b)] = true end
  end
  most = math.max(most, tools())
  return T.find_line(tb, TWO) ~= nil and not swapping()
end, "the second step")
T.assert(not both, "the old step should be gone before the new one shows")
T.assert(vim.tbl_count(before) >= 3 and vim.tbl_count(after) >= 3,
  ("the swap should fade out and in: %d and %d shades"):format(vim.tbl_count(before), vim.tbl_count(after)))
T.pass("a new step replaces the old one, fading out, then in")

T.wait(20000, function()
  most = math.max(most, tools())
  return T.find_line(tb, "+2 -1") ~= nil
end, "the edit, with its counts")
T.assert(most == 3, "the folded block should show at most 3 tools: " .. most)
T.assert(T.find_line(tb, "… 3 earlier"), "it should say how many came before:\n" .. T.text(tb))
local m = S.marks[T.find_line(tb, TWO)]
T.assert(m.kind == "text" and m.parent and not m.row.band, "the narration hangs from the block, on no band: " .. vim.inspect(m.kind))
T.pass("folded, the step shows its newest tools as they are when opened")

T.wait(20000, function()
  return S.effective() == "idle" and T.find_line(tb, "Done: the adapter") ~= nil and not swapping()
end, "turn end")
S.redraw()
T.assert(tools() == 0 and not T.find_line(tb, THREE), "only the header and the answer stay:\n" .. T.text(tb))
T.assert(not S.marks[T.find_line(tb, "Done: the adapter")].parent, "the answer is outside the block")
T.pass("the answer takes the last step's place, outside the block")

vim.api.nvim_set_current_win(tw)
vim.api.nvim_win_set_cursor(tw, { T.find_line(tb, "▸ work"), 0 })
T.keys("za")
T.wait(2000, function() return T.find_line(tb, ONE) and T.find_line(tb, THREE) and not next(S.folds or {}) end, "opened")
T.assert(T.find_line(tb, ONE) < T.find_line(tb, TWO) and T.find_line(tb, TWO) < T.find_line(tb, THREE), "the narrations in order")
T.assert(tools() == 12, "every tool shows: " .. tools())
vim.api.nvim_win_set_cursor(tw, { T.find_line(tb, TWO), 0 })
T.keys("za")
T.wait(2000, function() return not T.find_line(tb, ONE) and not next(S.folds or {}) end, "za on a narration folds the block")
T.assert(T.find_line(tb, "Done: the adapter"), "the answer stays")
T.pass("za opens the whole history, and folds it from a narration too")
T.done()

-- A narrow split: your messages are laid out for the width there is, so their
-- rows do not wrap, and the status bar leaves things out instead of running over.
local root = vim.env.HELLION_ROOT
local T = dofile(root .. "/tests/lib.lua")
local api = vim.api

local S = T.start_hellion(root)
T.wait(5000, function() return S.acp and S.acp.session_id ~= nil end, "acp session_id")
local tw, tb = T.win("Hellion transcript")
S.compose_set("a message long enough to take a few rows once the window is narrow")
S.send()
T.wait(5000, function() return T.find_line(tb, "Edited a.txt") and S.effective() == "idle" end, "the answer")
S.set_status({ context_window = { used_percentage = 40 },
  rate_limits = { five_hour = { used_percentage = 14 }, seven_day = { used_percentage = 32 } } })

for _, cols in ipairs({ 100, 60, 40, 34, 30, 24, 20 }) do
  vim.o.columns = cols
  S.invalidate(true)
  S.redraw()
  vim.cmd("redraw")
  for l, line in ipairs(T.lines(tb)) do
    if S.marks[l].kind == "user" then
      local h = api.nvim_win_text_height(tw, { start_row = l - 1, end_row = l - 1 }).all
      T.assert(h == 1, ("at %d columns row %d takes %d screen rows: %q"):format(cols, l, h, line))
    end
  end
end
T.pass("a message keeps its shape in a narrow window")

for _, cols in ipairs({ 100, 60, 40, 34 }) do
  vim.o.columns = cols
  vim.wait(400) -- (drawn on a timer)
  T.assert(vim.wo[tw].statusline:find("Opus", 1, true), "no model on the status bar at " .. cols)
  local bar = vim.wo[tw].statusline:gsub("%%=", "")
  local n = api.nvim_eval_statusline(bar, { winid = tw, maxwidth = 9999 }).width
  T.assert(n <= cols, ("the status bar is %d wide in %d columns"):format(n, cols))
end
T.pass("the status bar fits a narrow window")
T.done()

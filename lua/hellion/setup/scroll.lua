-- Half a window, not at once but in a few steps.
local STEP, STEPS = 15, 5 -- (ms, how many)
local timer
return function(dir)
  local win = vim.api.nvim_get_current_win()
  local left = vim.v.count > 0 and vim.v.count or math.max(1, math.floor(vim.api.nvim_win_get_height(win) / 2))
  if timer then timer:stop() timer:close() timer = nil end
  local each, key = math.ceil(left / STEPS), vim.keycode(dir > 0 and "<C-d>" or "<C-u>")
  local function go()
    if not vim.api.nvim_win_is_valid(win) or vim.api.nvim_get_current_win() ~= win then left = 0 end
    if left > 0 then
      vim.cmd("normal! " .. math.min(each, left) .. key)
      vim.wo[win].scroll = 0 -- (a count would be kept for the next time)
      left = left - each
    end
    if left <= 0 and timer then timer:stop() timer:close() timer = nil end
  end
  go()
  if left <= 0 then return end
  timer = vim.uv.new_timer()
  timer:start(STEP, STEP, vim.schedule_wrap(function() if timer then go() end end))
end

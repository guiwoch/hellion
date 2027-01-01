-- When a frame happens: the first change at once, then one per tick at most, none when all is quiet.
-- One for everything. A thing has frame(now) -> quiet work left, and when something moves, in how many ms it wants the next frame.
local S = { TICK = 16, QUIET = 4 }
local due, timer, last, at = {}, nil, 0, 0
function S.now() return vim.uv.hrtime() / 1e6 end

local function ask(after)
  if timer then
    if S.now() + after >= at - 1 then return end -- (one that comes soon enough is on its way)
    if not timer:is_closing() then timer:stop() timer:close() end
  end
  at = S.now() + after
  timer = vim.defer_fn(function()
    timer, last = nil, S.now()
    local things, quiet, moving = due, false, nil
    due = {}
    for x in pairs(things) do
      local ok, q, m = xpcall(x.frame, debug.traceback, x, last)
      if not ok then vim.schedule(function() error(q, 0) end)
      elseif q or m then due[x], quiet, moving = true, quiet or q, m and math.min(m, moving or m) or moving end
    end
    if next(due) then ask(quiet and moving ~= 0 and S.QUIET or math.max(1, math.ceil(math.max(S.TICK, moving or 0) - (S.now() - last)))) end
  end, after)
end

function S.wake(thing)
  due[thing] = true
  ask(math.max(0, math.ceil(S.TICK - (S.now() - last))))
end
return S

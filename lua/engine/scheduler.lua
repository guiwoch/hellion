-- When a frame happens: the first change at once, then one per tick at most, none when all is quiet.
-- One for everything. A thing has frame(now) -> quiet work left, something moving.
local S = { TICK = 16, QUIET = 4 }
local due, timer, last = {}, nil, 0
function S.now() return vim.uv.hrtime() / 1e6 end

local function ask(after)
  if timer then return end
  timer = vim.defer_fn(function()
    timer, last = nil, S.now()
    local things, quiet, moving = due, false, false
    due = {}
    for x in pairs(things) do
      local ok, q, m = xpcall(x.frame, debug.traceback, x, last)
      if not ok then vim.schedule(function() error(q, 0) end)
      elseif q or m then due[x], quiet, moving = true, quiet or q, moving or m end
    end
    if next(due) then ask(quiet and not moving and S.QUIET or math.max(1, S.TICK - (S.now() - last))) end
  end, after)
end

function S.wake(thing)
  due[thing] = true
  ask(math.max(0, math.ceil(S.TICK - (S.now() - last))))
end
return S

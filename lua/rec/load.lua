-- A recording, read back: its screens as text, and everything else in order.
local grid = require("rec.grid")
local M = {}

-- Every line of the file, in order of time. An unfinished last line (the
-- recorder was killed) is left out.
local function entries(path)
  local f, err = io.open(path, "r")
  if not f then return nil, err end
  local head, list, bad = nil, {}, 0
  for line in f:lines() do
    local ok, e = pcall(vim.json.decode, line, { luanil = { object = true, array = true } })
    if not ok or type(e) ~= "table" then bad = bad + 1
    elseif not head then head = e
    else e.i = #list + 1 list[#list + 1] = e end
  end
  f:close()
  if not head or not head.v then return nil, path .. " is not a recording" end
  if head.v > 1 then return nil, path .. " was made by a newer rec (format " .. head.v .. ")" end
  table.sort(list, function(a, b) if a.t ~= b.t then return a.t < b.t end return a.i < b.i end)
  return head, list, bad
end

-- Runs through the screens: on(t, g) for each complete one, g being the live
-- grid (see grid.lua), good only during the call. Return true to stop.
function M.walk(path, on)
  local head, list, bad = entries(path)
  if not head then return nil, list end
  local g = grid.new()
  for _, e in ipairs(list) do
    if e.s == "screen" then
      for _, ev in ipairs(e.e) do
        if g.apply(ev) and on(e.t, g) then return head, list, bad end
      end
    end
  end
  return head, list, bad
end

-- { head, frames = { { t, lines = { [0] = … }, cur, mode, w, h } }, moves = { t, … }, events, bad }
-- Screens equal to the one before are left out: only the cursor or mode may have moved (recorded in `moves`).
function M.read(path)
  local frames, moves, last = {}, {}, nil
  local head, list, bad = M.walk(path, function(t, g)
    local lines, same = g.lines(), last ~= nil and last.h == g.h
    if same then for y = 0, g.h - 1 do if lines[y] ~= last.lines[y] then same = false break end end end
    if same then
      if last.cur[1] ~= g.cur[1] or last.cur[2] ~= g.cur[2] or last.mode ~= g.mode then moves[#moves + 1] = t end
      last.cur, last.mode = { g.cur[1], g.cur[2] }, g.mode
      return
    end
    last = { t = t, lines = lines, cur = { g.cur[1], g.cur[2] }, mode = g.mode, w = g.w, h = g.h }
    frames[#frames + 1] = last
  end)
  if not head then return nil, list end
  local events = vim.tbl_filter(function(e) return e.s ~= "screen" end, list)
  return { head = head, frames = frames, moves = moves, events = events, bad = bad, length = #list > 0 and list[#list].t or 0 }
end

-- the screen that was up at time t, and its number
function M.at(rec, t)
  local best
  for i, f in ipairs(rec.frames) do if f.t <= t then best = i else break end end
  best = best or 1
  return rec.frames[best], best
end

return M

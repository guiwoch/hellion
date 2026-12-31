-- What changed between two screens, movement told as movement.
local M = {}

-- Long enough to be recognised elsewhere on screen. Rows of one repeated
-- character (rules, bands) are everywhere.
local function telling(s)
  local bare = s:gsub("%s+", "")
  return #bare >= 6 and bare:gsub(vim.pesc(bare:sub(1, 1)), "") ~= ""
end
M.telling = telling

local function where(lines, h)
  local at = {}
  for y = 0, h - 1 do
    local s = lines[y]
    if s and telling(s) then at[s] = at[s] or {} table.insert(at[s], y) end
  end
  return at
end

-- For each row of b, the row of a it came from. A row found in several places
-- goes the way of the row above it, else to the nearest.
local function origins(a, b)
  local at, from, taken, prev = where(a.lines, a.h), {}, {}, nil
  for y = 0, b.h - 1 do
    local s = b.lines[y]
    local list = telling(s) and at[s]
    if list then
      local best
      for _, o in ipairs(list) do
        if not taken[o] then
          if prev and y - o == prev then best = o break end
          if not best or math.abs(y - o) < math.abs(y - best) then best = o end
        end
      end
      if best then from[y], taken[best], prev = best, true, y - best end
    end
  end
  return from, taken
end

-- { { first, last, by } } : the rows of a that moved, by how many (down is +)
function M.moves(a, b)
  local from = origins(a, b)
  local out, cur = {}, nil
  for y = 0, b.h - 1 do
    local o = from[y]
    if o then
      local by = y - o
      if cur and cur.by == by then cur.last, cur.rows = o, cur.rows + 1
      else cur = { first = o, last = o, by = by, rows = 1 } out[#out + 1] = cur end
    end
  end
  return vim.tbl_filter(function(m) return m.by ~= 0 end, out)
end

-- how the content as a whole moved: the move most rows made, 0 when most stayed
function M.shift(a, b)
  local from, votes, best = origins(a, b), {}, nil
  for y, o in pairs(from) do votes[y - o] = (votes[y - o] or 0) + 1 end
  for by, n in pairs(votes) do
    if not best or n > votes[best] or (n == votes[best] and math.abs(by) < math.abs(best)) then best = by end
  end
  return best or 0, best and votes[best] or 0
end

-- { moves, rows = { { kind = "changed"|"new"|"gone", y, old, new } } }
function M.diff(a, b)
  local from, taken = origins(a, b)
  local rows = {}
  for y = 0, math.max(a.h, b.h) - 1 do
    local old, new = a.lines[y] or "", b.lines[y] or ""
    local known = from[y] ~= nil -- (what is here now was elsewhere, or here)
    local left = taken[y] -- (what was here is still somewhere)
    if old ~= new then
      local has_new, has_old = new:find("%S") and not known, old:find("%S") and not left
      if has_new and has_old then rows[#rows + 1] = { kind = "changed", y = y, old = old, new = new }
      elseif has_new then rows[#rows + 1] = { kind = "new", y = y, new = new }
      elseif has_old then rows[#rows + 1] = { kind = "gone", y = y, old = old } end
    end
  end
  return { moves = M.moves(a, b), rows = rows }
end

return M

-- Rules any recording can be held against. Each is a function: a recording
-- in (load.lua), a list of { t, text, frames? } out. A new one is one entry.
local compare = require("rec.compare")
local M = { list = {} }

M.LIMITS = { back_ms = 250, slow_key_ms = 100, wait_ms = 2000, growth_mb = 100 }

function M.add(name, about, fn) M.list[#M.list + 1] = { name = name, about = about, fn = fn } end

local function last_key(rec, t)
  local best
  for _, e in ipairs(rec.events) do
    if e.t > t then break end
    if e.s == "key" then best = e end
  end
  return best
end
local function after_key(rec, t)
  local k = last_key(rec, t)
  return k and t - k.t < 1000 and (" (%.0f ms after %s)"):format(t - k.t, k.n) or " (no key pressed just before)"
end

M.add("bounce", "content moves one way, then back the other way", function(rec)
  local out, prev = {}, nil
  for i = 2, #rec.frames do
    local a, b = rec.frames[i - 1], rec.frames[i]
    local by, rows = 0, 0
    if a.w == b.w and a.h == b.h then by, rows = compare.shift(a, b) end
    if by ~= 0 and rows >= 2 then
      if prev and prev.by * by < 0 and b.t - prev.t <= M.LIMITS.back_ms then
        local function dir(n) return (n > 0 and "down " or "up ") .. math.abs(n) end
        out[#out + 1] = { t = prev.t, frames = { prev.i - 1, i }, text = ("content moved %s, then %s, %.0f ms apart%s")
          :format(dir(prev.by), dir(by), b.t - prev.t, after_key(rec, prev.t)) }
      end
      prev = { by = by, t = b.t, i = i }
    end
  end
  return out
end)

M.add("flicker", "content leaves the screen and comes right back", function(rec)
  local out, gone = {}, {} -- text -> when it left, and where it would be by now
  for i = 2, #rec.frames do
    local a, b = rec.frames[i - 1], rec.frames[i]
    local now, before = {}, {}
    for y = 0, b.h - 1 do now[b.lines[y]] = y end
    for y = 0, a.h - 1 do before[a.lines[y]] = y end
    local by = next(gone) and compare.shift(a, b) or nil
    if by and by ~= 0 then for _, g in pairs(gone) do g.y = g.y + by end end
    local back = {}
    for y = 0, b.h - 1 do
      local s = b.lines[y]
      local g = gone[s]
      if g and not before[s] then
        -- (elsewhere: another row that reads the same)
        if b.t - g.t <= M.LIMITS.back_ms and math.abs(y - g.y) <= 2 then back[#back + 1] = { y = y, s = s, g = g } end
        gone[s] = nil
      end
    end
    if #back > 0 then
      local g = back[1].g
      out[#out + 1] = { t = g.t, frames = { g.i, i }, text = ("%d row%s gone for %.0f ms: %s")
        :format(#back, #back == 1 and "" or "s", b.t - g.t, vim.trim(back[1].s):sub(1, 60)) }
    end
    for y = 0, a.h - 1 do
      local s = a.lines[y]
      if compare.telling(s) and not now[s] then gone[s] = { t = b.t, i = i, y = y + (by or compare.shift(a, b)) } end
    end
  end
  return out
end)

M.add("blank", "an empty screen between two full ones", function(rec)
  local out = {}
  local function full(f) local n = 0 for y = 0, f.h - 1 do if compare.telling(f.lines[y]) then n = n + 1 end end return n end
  for i = 2, #rec.frames - 1 do
    if full(rec.frames[i - 1]) >= 4 and full(rec.frames[i]) == 0 and full(rec.frames[i + 1]) >= 4 then
      out[#out + 1] = { t = rec.frames[i].t, frames = { i }, text = ("blank for %.0f ms"):format(rec.frames[i + 1].t - rec.frames[i].t) }
    end
  end
  return out
end)

M.add("slow key", "a key that shows nothing for a while, then something", function(rec)
  local out, fi, mi = {}, 1, 1
  local moves = rec.moves or {}
  for n, e in ipairs(rec.events) do
    if e.s == "key" then
      while rec.frames[fi] and rec.frames[fi].t < e.t do fi = fi + 1 end
      while moves[mi] and moves[mi] < e.t do mi = mi + 1 end
      local f, m, later = rec.frames[fi], moves[mi], nil
      for k = n + 1, #rec.events do if rec.events[k].s == "key" then later = rec.events[k].t break end end
      local first_t = f and f.t
      if m and (not first_t or m < first_t) then first_t = m end
      -- (a key may rightly change nothing; what comes a second later is not its doing)
      if first_t and first_t - e.t > M.LIMITS.slow_key_ms and first_t - e.t < 1000 and not (later and later < first_t) then
        out[#out + 1] = { t = e.t, frames = { fi }, text = ("%s: first change after %.0f ms"):format(e.n, first_t - e.t) }
      end
    end
  end
  return out
end)

M.add("waiting", "a request with no answer for long (reported by the program)", function(rec)
  local out, open = {}, {}
  local function close(key, t)
    local r = open[key]
    if r and t - r.t > M.LIMITS.wait_ms then
      out[#out + 1] = { t = r.t, text = ("%s: %s"):format(r.what, t == math.huge and "never answered" or ("answered after %.1f s"):format((t - r.t) / 1000)) }
    end
    open[key] = nil
  end
  for _, e in ipairs(rec.events) do
    local d = type(e.d) == "table" and e.d or {}
    if e.n == "request" and d.id then open[e.s .. ":" .. d.id] = { t = e.t, what = d.what or "request " .. d.id }
    elseif e.n == "answer" and d.id then close(e.s .. ":" .. d.id, e.t) end
  end
  for key, r in pairs(open) do if rec.length - r.t > M.LIMITS.wait_ms then close(key, math.huge) end end
  return out
end)

M.add("memory", "the program grows a lot while recorded", function(rec)
  local first, last
  for _, e in ipairs(rec.events) do
    if e.s == "machine" and e.procs[1] then first = first or e last = e end
  end
  if not first or last.procs[1].mb - first.procs[1].mb < M.LIMITS.growth_mb then return {} end
  return { { t = first.t, text = ("%s grew from %.0f to %.0f MB in %.0f s"):format(first.procs[1].name,
    first.procs[1].mb, last.procs[1].mb, (last.t - first.t) / 1000) } }
end)

-- every rule, or the named ones: { { rule, t, text, frames } } in order of time
function M.run(rec, names)
  local out = {}
  for _, r in ipairs(M.list) do
    if not names or vim.tbl_contains(names, r.name) then
      for _, p in ipairs(r.fn(rec)) do p.rule = r.name out[#out + 1] = p end
    end
  end
  table.sort(out, function(a, b) return a.t < b.t end)
  return out
end

return M

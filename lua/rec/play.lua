-- A recording shown again in the terminal, with its colours.
local load = require("rec.load")
local M = {}

local function rgb(n, kind) return ("\27[%d;2;%d;%d;%dm"):format(kind, math.floor(n / 65536) % 256, math.floor(n / 256) % 256, n % 256) end

-- one row as text with colours
function M.paint(g, y)
  local t, a = g.cells(y)
  local out, id = {}, nil
  for x = 1, g.w do
    if a[x] ~= id then
      id = a[x]
      local h = g.hl[id] or {}
      local fg, bg = h.foreground or g.colors.fg, h.background or g.colors.bg
      if h.reverse then fg, bg = bg or 0, fg or 0xffffff end
      out[#out + 1] = "\27[0m" .. (fg and fg >= 0 and rgb(fg, 38) or "") .. (bg and bg >= 0 and rgb(bg, 48) or "")
        .. (h.bold and "\27[1m" or "") .. (h.italic and "\27[3m" or "") .. ((h.underline or h.undercurl) and "\27[4m" or "")
        .. (h.strikethrough and "\27[9m" or "")
    end
    out[#out + 1] = t[x]
  end
  return table.concat(out) .. "\27[0m"
end

-- problems: { { t, rule, text } }, shown as they pass and jumped to with n / N
function M.run(path, opts, problems)
  local shots, prev = {}, nil -- { t, rows = painted, cur }; rows equal to the last screen's are shared
  local head, err = load.walk(path, function(t, g)
    local rows, same = {}, prev ~= nil
    for y = 0, g.h - 1 do
      rows[y] = M.paint(g, y)
      if prev and prev.rows[y] == rows[y] then rows[y] = prev.rows[y] else same = false end
    end
    if same and prev.cur[1] == g.cur[1] and prev.cur[2] == g.cur[2] then return end
    prev = { t = t, rows = rows, cur = { g.cur[1], g.cur[2] }, h = g.h }
    shots[#shots + 1] = prev
  end)
  if not head then return nil, err end
  if #shots == 0 then return nil, "no screens in it" end

  local tty = vim.uv.new_tty(0, true)
  if not tty then return nil, "play needs a terminal" end
  tty:set_mode(1)
  local out = io.stdout
  out:setvbuf("full")
  out:write("\27[?1049h\27[?25l\27[2J")
  local i, playing, speed, quit, shown = 1, not opts.step, opts.speed or 1, false, nil
  for n, s in ipairs(shots) do if s.t <= (opts.from or 0) then i = n end end

  local function note()
    for _, p in ipairs(problems) do
      if math.abs(p.t - shots[i].t) < 150 then return "  " .. p.rule .. ": " .. p.text end
    end
    return ""
  end
  local function draw()
    local s = shots[i]
    out:write("\27[?2026h") -- all at once, where the terminal can
    for y = 0, s.h - 1 do
      if not shown or shown.rows[y] ~= s.rows[y] then out:write(("\27[%d;1H"):format(y + 1), s.rows[y], "\27[K") end
    end
    local status = (" %s %.0f ms  screen %d/%d  x%g%s  (space play · h l step · n N problem · - + speed · q) ")
      :format(playing and "▶" or "‖", s.t, i, #shots, speed, note())
    out:write(("\27[%d;1H\27[7m%s\27[0m\27[K"):format(s.h + 1, vim.fn.strcharpart(status, 0, (tty:get_winsize() or 80) - 1)))
    out:write(("\27[%d;%dH\27[7m \27[0m"):format(s.cur[1] + 1, s.cur[2] + 1), "\27[?2026l")
    out:flush()
    -- (the cursor's cell was drawn over: that row again next time)
    shown = { rows = setmetatable({ [s.cur[1]] = false }, { __index = s.rows }) }
  end
  local function go(n) i = math.max(1, math.min(#shots, n)) draw() end
  local function jump(dir)
    local best
    for _, p in ipairs(problems) do
      if (p.t - shots[i].t) * dir > 0.5 and (not best or (best.t - p.t) * dir > 0) then best = p end
    end
    if best then playing = false for n, s in ipairs(shots) do if s.t <= best.t then i = n end end draw() end
  end
  local keys = {
    q = function() quit = true end, ["\3"] = function() quit = true end, ["\27"] = function() quit = true end,
    [" "] = function() playing = not playing if playing and i == #shots then i = 1 end draw() end,
    l = function() playing = false go(i + 1) end, h = function() playing = false go(i - 1) end,
    g = function() go(1) end, G = function() go(#shots) end,
    n = function() jump(1) end, N = function() jump(-1) end,
    ["+"] = function() speed = math.min(16, speed * 2) draw() end, ["-"] = function() speed = math.max(1 / 64, speed / 2) draw() end,
  }
  local ok, run_err = pcall(function()
    tty:read_start(function(_, data)
      local s, pos, n = data or "q", 1, #(data or "q")
      while pos <= n do
        if s:sub(pos, pos) == "\27" and pos < n and s:sub(pos + 1, pos + 1) == "[" then
          local seq_end = s:find("[@-~]", pos + 2) or n
          local code = s:sub(pos + 2, seq_end)
          if code == "C" then keys.l() elseif code == "D" then keys.h() end
          pos = seq_end + 1
        else
          local ch = s:sub(pos, pos)
          if keys[ch] then keys[ch]() end
          pos = pos + 1
        end
      end
    end)
    draw()
    while not quit do
      if playing and shots[i + 1] then
        local wait = math.max(1, (shots[i + 1].t - shots[i].t) / speed)
        local from = i
        vim.wait(math.min(wait, 2000), function() return quit or not playing or i ~= from end, 1) -- (long pauses are cut to 2 s)
        if playing and not quit and i == from then go(i + 1) end
      else
        if playing then playing = false draw() end
        vim.wait(200, function() return quit or playing end, 5)
      end
    end
  end)
  pcall(function() tty:set_mode(0) end)
  if not tty:is_closing() then tty:close() end
  out:write("\27[?25h\27[?1049l")
  out:flush()
  if not ok then return nil, run_err end
  return true
end

return M

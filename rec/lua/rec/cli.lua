local here = vim.fs.dirname(vim.uv.fs_realpath(debug.getinfo(1, "S").source:sub(2)))
package.path = vim.fs.dirname(here) .. "/?.lua;" .. package.path
local load, compare, rules = require("rec.load"), require("rec.compare"), require("rec.rules")

local HELP = [[
rec: record what a running nvim shows, and ask about it

  rec start SOCKET [-o FILE] [--for SECONDS] [--no-keys] [--size 140x40]
        record until it ends, the time is up, or ctrl-c
        SOCKET: the program's v:servername. --size: only for an nvim with no terminal
  rec summary FILE            what happened, in order
  rec problems FILE [RULE …]  what the rules found; fails (exit 1) when they found any
  rec rules                   the rules
  rec show FILE TIME          the screen at that time, as text (--color: as it looked)
  rec diff FILE TIME TIME     what changed between two times, movement as movement
  rec events FILE [SOURCE]    everything else, in order: keys, what the program reported
  rec machine FILE            memory and cpu of the program and all it started
  rec play FILE [--speed N] [--from TIME] [--step]
  rec format                  how the file is written

TIME: 2502, 2502ms or 2.5s, from the start. --json: answers as data.
]]

local FORMAT = [[
A recording is one JSON object per line. Times (t) are ms from the start.

  first line   { v = 1, started, t0, pid, cwd, argv }   t0: vim.uv.hrtime() then
  others       { s = source, t, … }

  s = "screen"    e: nvim's own UI updates (:help ui-linegrid), only those that say what is on screen
  s = "machine"   procs: { { pid, name, mb, cpu } }, the program first, then all it started
  s = "key"       n: the key as typed, d.mode
  any other s     the program's reports (lua/rec/report.lua): n name, d data
                  n = "request" with d = { id, what }, then n = "answer" with d = { id }:
                  the rule "waiting" follows them

Unknown fields and sources are ignored. Fields are added, not renamed, within a version.
A recording holds everything that was on screen and typed. Keep it to yourself.
]]

local args, opt = {}, {}
do
  local takes = { ["-o"] = "file", ["--for"] = "seconds", ["--size"] = "size", ["--speed"] = "speed", ["--from"] = "from" }
  local i = 1
  while _G.arg[i] do
    local a = _G.arg[i]
    if takes[a] then i = i + 1 opt[takes[a]] = _G.arg[i]
    elseif a:match("^%-%-") then opt[a:sub(3):gsub("%-", "_")] = true
    else args[#args + 1] = a end
    i = i + 1
  end
end

local function out(s) io.stdout:write(s, "\n") end
local function fail(s) io.stderr:write("rec: ", tostring(s), "\n") os.exit(2) end
local function time(s)
  if not s then fail("which time? (like 2502, or 2.5s)") end
  local n, unit = s:match("^([%d.]+)(m?s?)$")
  n = tonumber(n)
  if not n then fail("not a time: " .. s) end
  return unit == "s" and n * 1000 or n
end
local function open()
  if not args[2] then fail("which recording?") end
  local rec, err = load.read(args[2])
  if not rec then fail(err) end
  if #rec.frames == 0 then fail("no screens in it") end
  return rec
end
local function rows(a, b) return a == b and "row " .. a or ("rows %d-%d"):format(a, b) end

local cmd = {}

function cmd.start()
  if not args[2] then fail("which nvim? Give its socket (:echo v:servername)") end
  local w, h = (opt.size or "140x40"):match("^(%d+)x(%d+)$")
  if not w then fail("--size is like 140x40") end
  local file = opt.file or os.date("rec-%Y%m%d-%H%M%S.rec")
  local count, err = require("rec.source").record({
    socket = args[2], file = file, seconds = tonumber(opt.seconds), size = { tonumber(w), tonumber(h) }, keys = not opt.no_keys,
    ready = function(pid) io.stderr:write(("recording nvim %d to %s\n"):format(pid, file)) end,
  })
  if not count then fail(err) end
  io.stderr:write(("%s: %d screen updates, %d keys\n"):format(file, count.screen or 0, count.key or 0))
end

function cmd.problems()
  local rec, names = open(), #args > 2 and vim.list_slice(args, 3) or nil
  local found = rules.run(rec, names)
  if opt.json then out(vim.json.encode(found))
  else
    for _, p in ipairs(found) do out(("%7.0f ms  %-8s  %s"):format(p.t, p.rule, p.text)) end
    if #found == 0 then out("nothing found") end
  end
  if #found > 0 then os.exit(1) end
end

function cmd.rules() for _, r in ipairs(rules.list) do out(("%-9s %s"):format(r.name, r.about)) end end

function cmd.show()
  if not args[2] then fail("which recording?") end
  local t = time(args[3])
  if opt.color then
    local play, last = require("rec.play"), nil
    local ok, err = load.walk(args[2], function(at, g)
      if at > t and last then return true end
      last = {}
      for y = 0, g.h - 1 do last[#last + 1] = play.paint(g, y) end
    end)
    if not ok then fail(err) end
    return out(table.concat(last or {}, "\n"))
  end
  local rec = open()
  local f, i = load.at(rec, t)
  if opt.json then
    local lines = {}
    for y = 0, f.h - 1 do lines[y + 1] = f.lines[y] end
    return out(vim.json.encode({ t = f.t, screen = i, cursor = f.cur, mode = f.mode, w = f.w, h = f.h, lines = lines }))
  end
  out(("screen %d of %d, since %.0f ms, %dx%d, cursor row %d col %d, %s mode"):format(i, #rec.frames, f.t, f.w, f.h, f.cur[1], f.cur[2], f.mode))
  for y = 0, f.h - 1 do out(("%3d│%s"):format(y, f.lines[y])) end
end

function cmd.diff()
  local rec = open()
  local a, ai = load.at(rec, time(args[3]))
  local b, bi = load.at(rec, time(args[4]))
  local d = compare.diff(a, b)
  if opt.json then return out(vim.json.encode({ from = a.t, to = b.t, moves = d.moves, rows = d.rows })) end
  out(("screen %d (%.0f ms) -> screen %d (%.0f ms)"):format(ai, a.t, bi, b.t))
  for _, m in ipairs(d.moves) do
    out(("moved %s %d  %s: %s"):format(m.by > 0 and "down" or "up  ", math.abs(m.by), rows(m.first, m.last), vim.trim(a.lines[m.first]):sub(1, 60)))
  end
  for _, r in ipairs(d.rows) do
    if r.kind == "changed" then out(("changed row %d: %s\n          now: %s"):format(r.y, vim.trim(r.old), vim.trim(r.new)))
    else out(("%-7s row %d: %s"):format(r.kind, r.y, vim.trim(r.new or r.old))) end
  end
  if #d.moves + #d.rows == 0 then out("the same") end
end

function cmd.events()
  local rec = open()
  for _, e in ipairs(rec.events) do
    if (args[3] and e.s == args[3]) or (not args[3] and e.s ~= "machine") then
      e.i = nil
      if opt.json then out(vim.json.encode(e))
      else out(("%7.0f ms  %-8s %s %s"):format(e.t, e.s, e.n or "", e.d and vim.json.encode(e.d) or e.procs and vim.json.encode(e.procs) or "")) end
    end
  end
end

function cmd.machine()
  local rec, seen, order = open(), {}, {}
  for _, e in ipairs(rec.events) do
    if e.s == "machine" then
      for _, p in ipairs(e.procs) do
        if p.name ~= "ps" then
          local s = seen[p.pid]
          if not s then s = { pid = p.pid, name = p.name, first = p.mb, most = 0, cpu = 0, n = 0 } seen[p.pid] = s order[#order + 1] = s end
          s.last, s.most, s.cpu, s.n = p.mb, math.max(s.most, p.mb), s.cpu + p.cpu, s.n + 1
        end
      end
    end
  end
  for _, s in ipairs(order) do s.cpu = s.cpu / s.n end
  if opt.json then return out(vim.json.encode(order)) end
  out(("%-24s %7s %9s %9s %9s %6s"):format("program", "pid", "MB first", "MB last", "MB most", "cpu %"))
  for _, s in ipairs(order) do out(("%-24s %7d %9.1f %9.1f %9.1f %6.1f"):format(s.name:sub(1, 24), s.pid, s.first, s.last, s.most, s.cpu)) end
end

-- keys typed in a row are one line; between them, what the screen did
function cmd.summary()
  local rec = open()
  local found = rules.run(rec)
  local list = {}
  local function add(t, text) list[#list + 1] = { t = t, text = text, i = #list } end
  local typed
  local function flush() if typed then add(typed.t, "typed    " .. table.concat(typed.keys):gsub("<Space>", " ")) typed = nil end end
  for _, e in ipairs(rec.events) do
    if e.s == "key" then
      if typed and e.t - typed.last > 700 then flush() end
      typed = typed or { t = e.t, keys = {} }
      typed.last = e.t
      table.insert(typed.keys, e.n)
    elseif e.s ~= "machine" then
      add(e.t, ("%-8s %s %s"):format(e.s, e.n or "", e.d and vim.json.encode(e.d):sub(1, 100) or ""))
    end
  end
  flush()
  local from, n, rowsn -- a run of screens with no pause over 300 ms
  local function run_end(last)
    if n then add(from, ("screen   %d change%s in %.0f ms, %d rows"):format(n, n == 1 and "" or "s", last - from, rowsn)) end
  end
  for i = 2, #rec.frames do
    local a, b = rec.frames[i - 1], rec.frames[i]
    if not from or b.t - a.t > 300 then run_end(a.t) from, n, rowsn = b.t, 0, 0 end
    n = n + 1
    for y = 0, b.h - 1 do if a.lines[y] ~= b.lines[y] then rowsn = rowsn + 1 end end
  end
  if from then run_end(rec.frames[#rec.frames].t) end
  for _, p in ipairs(found) do add(p.t, ("PROBLEM  %s: %s"):format(p.rule, p.text)) end
  table.sort(list, function(a, b) if a.t ~= b.t then return a.t < b.t end return a.i < b.i end)
  if opt.json then return out(vim.json.encode({ head = rec.head, length = rec.length, screens = #rec.frames, list = list })) end
  out(("%s, nvim %s in %s: %.1f s, %d screens, %d problem%s%s"):format(rec.head.started, rec.head.pid, rec.head.cwd, rec.length / 1000,
    #rec.frames, #found, #found == 1 and "" or "s", rec.bad > 0 and (", %d unreadable lines"):format(rec.bad) or ""))
  for _, l in ipairs(list) do out(("%7.0f ms  %s"):format(l.t, l.text)) end
end

function cmd.play()
  local rec = open()
  local ok, err = require("rec.play").run(args[2], { speed = tonumber(opt.speed), from = opt.from and time(opt.from), step = opt.step }, rules.run(rec))
  if not ok then fail(err) end
end

function cmd.format() io.stdout:write(FORMAT) end
function cmd.help() io.stdout:write(HELP) end

local fn = cmd[args[1] or "help"]
if not fn then fail("no such command: " .. args[1] .. " (rec help)") end
fn()

-- Recording: a running nvim's screen, its keys, the machine, and whatever the
-- program reports itself (report.lua), written to one file on one clock.
local wire, grid = require("rec.wire"), require("rec.grid")
local M = {}

M.VERSION = 1
local HUGE = 1000 -- asked for as our size: nvim uses the smallest screen, so never ours

-- runs inside the recorded nvim: each key typed, until the recorder is gone
local KEYS = [[
local chan = ...
vim.g.rec_channel = chan
local ns = vim.api.nvim_create_namespace("rec_keys")
vim.on_key(function(_, typed)
  if typed == nil or typed == "" then return end
  if not pcall(vim.rpcnotify, chan, "rec", "key", vim.fn.keytrans(typed), { mode = vim.fn.mode(1) }, vim.uv.hrtime()) then
    vim.on_key(nil, ns)
    vim.g.rec_channel = nil
  end
end, ns)
]]
local NO_KEYS = "vim.g.rec_channel = ..."

-- the process and all it started, with memory (MB) and CPU (%)
local function machine(pid, cb)
  vim.system({ "ps", "-axo", "pid=,ppid=,rss=,pcpu=,comm=" }, { text = true }, function(r)
    local by, kids = {}, {}
    for line in (r.stdout or ""):gmatch("[^\n]+") do
      local p, pp, rss, cpu, name = line:match("^%s*(%d+)%s+(%d+)%s+(%d+)%s+([%d.,]+)%s+(.*)$")
      if p then
        p, pp = tonumber(p), tonumber(pp)
        by[p] = { pid = p, name = name:match("[^/]+$") or name, mb = math.floor(rss / 102.4 + 0.5) / 10,
          cpu = tonumber((cpu:gsub(",", "."))) }
        kids[pp] = kids[pp] or {}
        table.insert(kids[pp], p)
      end
    end
    local out, todo = {}, { pid }
    while #todo > 0 do
      local p = table.remove(todo)
      if by[p] then out[#out + 1] = by[p] end
      for _, k in ipairs(kids[p] or {}) do todo[#todo + 1] = k end
    end
    cb(out)
  end)
end

-- opts: socket, file, seconds, size { w, h } (only when nvim has no screen), keys (false: not), every (ms, machine)
function M.record(opts)
  local fd, ferr = vim.uv.fs_open(opts.file, "w", tonumber("600", 8)) -- it holds all that was on screen
  if not fd then return nil, ferr end
  vim.uv.fs_close(fd)
  local file
  file, ferr = io.open(opts.file, "w")
  if not file then return nil, ferr end
  local t0 = vim.uv.hrtime()
  local count, stop = { screen = 0 }, false
  local c, size

  local function put(s, at, line)
    line.s, line.t = s, math.floor((at - t0) / 1e4 + 0.5) / 100
    file:write(vim.json.encode(line), "\n")
    count[s] = (count[s] or 0) + 1
  end

  local function on(method, args)
    if stop then return end
    local now = vim.uv.hrtime()
    if method == "redraw" then
      local kept = {}
      for _, ev in ipairs(args) do
        if grid.KEPT[ev[1]] then
          if ev[1] == "grid_resize" then
            local w, h = ev[#ev][2], ev[#ev][3]
            -- the last real screen left: keep its size instead of recording/growing to ours
            if w == HUGE and h == HUGE and size then c.send("nvim_ui_try_resize", size) ev = nil else size = { w, h } end
          elseif ev[1] == "hl_attr_define" then
            for i = 2, #ev do ev[i] = { ev[i][1], ev[i][2] } end -- (the rest is for terminals and names)
          end
          if ev then kept[#kept + 1] = ev end
        end
      end
      if #kept > 0 then put("screen", now, { e = kept }) end
    elseif method == "rec" then
      -- source, name, data, hrtime: the program's own time, the same clock as ours
      local at = tonumber(args[4]) or now
      put(tostring(args[1]), at, { n = args[2], d = args[3] ~= vim.NIL and args[3] or nil })
    end
  end

  local err
  c, err = wire.connect(opts.socket, on)
  if not c then file:close() os.remove(opts.file) return nil, err end
  local function must(method, args)
    local e, r = c.call(method, args)
    if e then error(method .. ": " .. tostring(e), 0) end
    return r
  end

  local timer, signals = nil, {}
  local ok, why = pcall(function()
    local chan = must("nvim_get_api_info", {})[1]
    local pid = must("nvim_call_function", { "getpid", {} })
    local uis = must("nvim_list_uis", {})
    file:write(vim.json.encode({ v = M.VERSION, started = os.date("%Y-%m-%dT%H:%M:%S"), t0 = t0, pid = pid,
      cwd = must("nvim_call_function", { "getcwd", {} }), argv = must("nvim_get_vvar", { "argv" }) }), "\n")
    must("nvim_exec_lua", { opts.keys == false and NO_KEYS or KEYS, { chan } })
    local w, h = HUGE, HUGE
    if #uis == 0 then w, h = opts.size[1], opts.size[2] end
    must("nvim_ui_attach", { w, h, { rgb = true, ext_linegrid = true } })

    local busy = false
    local function sample()
      if busy or stop then return end
      busy = true
      local at = vim.uv.hrtime()
      machine(pid, function(procs)
        busy = false
        if not stop then put("machine", at, { procs = procs }) end
      end)
    end
    timer = vim.uv.new_timer()
    timer:start(0, opts.every or 1000, sample)

    for _, name in ipairs({ "sigusr1" }) do -- (bin/rec sends it on ctrl-c)
      local s = vim.uv.new_signal()
      s:start(name, function() stop = true end)
      signals[#signals + 1] = s
    end
    if opts.ready then opts.ready(pid) end
    local ends = opts.seconds and vim.uv.hrtime() + opts.seconds * 1e9
    while not stop and not c.closed and not (ends and vim.uv.hrtime() >= ends) do
      vim.wait(200, function() return stop or c.closed or (ends and vim.uv.hrtime() >= ends) end, 10)
    end
    stop = true
    if not c.closed then
      c.call("nvim_exec_lua", { 'vim.g.rec_channel = nil vim.on_key(nil, vim.api.nvim_create_namespace("rec_keys"))', {} })
    end
  end)
  stop = true
  if timer and not timer:is_closing() then timer:close() end
  for _, s in ipairs(signals) do if not s:is_closing() then s:close() end end
  c.close()
  file:close()
  if not ok then return nil, why end
  return count
end

return M

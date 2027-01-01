-- a real nvim recorded, and the commands
local T = dofile(vim.fs.dirname(arg[0]) .. "/lib.lua")
local wire = require("rec.wire")
local sock, file = T.dir .. "/s", T.dir .. "/live.rec"
local app = vim.system({ "nvim", "--clean", "-n", "--headless", "--listen", sock })
local c, err
vim.wait(3000, function()
  c, err = wire.connect(sock, function() end)
  return c ~= nil
end, 20)
assert(c, err)
local rec = vim.system({ T.root .. "/bin/rec", "start", sock, "-o", file, "--size", "70x15" }, { text = true })
vim.wait(5000, function() local _, chan = c.call("nvim_get_var", { "rec_channel" }) return type(chan) == "number" end, 20)
vim.wait(200, function() return false end)
local function pause(ms) vim.wait(ms or 80, function() return false end) end
for _, k in ipairs({ "i", "h", "e", "l", "l", "o", " ", "日", "<Esc>" }) do c.call("nvim_input", { k }) pause(30) end
c.call("nvim_exec_lua", { "package.path = ... .. '/lua/?.lua;' .. package.path require('rec.report')('engine', 'frame', { why = 'test' })", { T.root } })
c.call("nvim_input", { "o<CR>below<Esc>" })
pause(200)
rec:kill("sigint")
local ended = rec:wait(5000)
pause(50)
local left, chan_after = c.call("nvim_get_var", { "rec_channel" })
c.call("nvim_input", { "x" })
local alive, value = c.call("nvim_eval", { "1 + 1" })

T.done({
  { "ctrl-c ends it cleanly, and the program goes on without a trace", function()
    T.eq(ended.code, 0, ended.stderr)
    T.eq({ alive, value }, { nil, 2 })
    assert(left or chan_after == vim.NIL, "rec_channel is still set")
  end },
  { "only the user can read it", function() T.eq(bit.band(vim.uv.fs_stat(file).mode, 63), 0) end },
  { "the screen at the end, as it was", function()
    local out = T.rec("show", file, "60s")
    T.has(out, "hello 日") T.has(out, "below") T.has(out, "70x15")
  end },
  { "a wide character's keys, and reports, on the same clock", function()
    local out = T.rec("events", file)
    T.has(out, "key      h") T.has(out, "key      <Esc>") T.has(out, 'engine   frame {"why":"test"}')
    assert(out:find("key      h", 1, true) < out:find("engine", 1, true), "out of order")
  end },
  { "summary joins what was typed", function() T.has(T.rec("summary", file), "typed    ihello 日<Esc>") end },
  { "diff says what is new", function() T.has(T.rec("diff", file, "0", "60s"), "hello") end },
  { "the machine was watched", function() T.has(T.rec("machine", file), "nvim") end },
  { "every answer as data", function()
    for _, a in ipairs({ { "summary" }, { "show", "60s" }, { "diff", "0", "60s" }, { "machine" }, { "problems" } }) do
      local out = T.rec(a[1], file, a[2] or "--json", a[3] or "--json", "--json")
      assert(pcall(vim.json.decode, out), a[1] .. ": " .. out)
    end
  end },
  { "problems: exit 0 without any", function() local _, code = T.rec("problems", file, "bounce", "blank") T.eq(code, 0) end },
  { "wrong use is said, with exit 2", function()
    for _, a in ipairs({ { "start", T.dir .. "/none" }, { "show", file, "soon" }, { "nonsense" }, { "show", T.dir .. "/none", "1" } }) do
      local _, code, err = T.rec(unpack(a))
      T.eq(code, 2) T.has(err, "rec: ")
    end
  end },
  { "the nvim quits while recorded: the recording is whole", function()
    local f2 = T.dir .. "/quit.rec"
    local r = vim.system({ T.root .. "/bin/rec", "start", sock, "-o", f2 }, { text = true })
    vim.wait(4000, function() local _, ch = c.call("nvim_get_var", { "rec_channel" }) return type(ch) == "number" end, 20)
    pause(200)
    c.send("nvim_command", { "qa!" })
    T.eq(r:wait(5000).code, 0)
    T.has(T.rec("show", f2, "0"), "hello")
  end },
})

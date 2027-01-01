-- Runs a Lua file in an nvim on a terminal of its own: without a screen, the colours nvim reports for cells are wrong.
-- nvim --clean --headless -l tests/screen.lua FILE [COLUMNS] [LINES]   (its prints, errors and exit code come back)
local file, cols, lines, log = arg[1], tonumber(arg[2] or 140), tonumber(arg[3] or 50), vim.fn.tempname()
local code
-- (the nvim behind the terminal outlives it when it hangs: no more than 30 s of work for either)
local job = vim.fn.jobstart({ "sh", "-c", 'ulimit -t 30; exec "$@"', "sh", vim.v.progpath, "--clean", "-n", "-c", "lua " .. ([[
  local f = assert(io.open(%q, "w"))
  print = function(...) local t = { ... } for i = 1, select("#", ...) do t[i] = tostring(t[i]) end f:write(table.concat(t, " "), "\n") end
  finish = function(c) f:close() os.exit(c) end
  vim.defer_fn(function()
    local ok, e = xpcall(dofile, debug.traceback, %q)
    if not ok then print(e) finish(1) end
  end, 60)]]):format(log, file):gsub("\\?\n", " ") }, {
  pty = true, width = cols, height = lines, env = { TERM = "xterm-256color", COLORTERM = "truecolor" },
  on_exit = function(_, c) code = c end })
vim.wait(15000, function() return code ~= nil end, 5)
if not code then vim.fn.jobstop(job) io.stdout:write("no answer in 15 s\n") end
local f = io.open(log)
if f then io.stdout:write(f:read("*a")) f:close() os.remove(log) end
os.exit(code or 1)

-- Who may use whom, and who may touch nvim. A new need is a decision: change it here, on purpose.
local T = dofile(vim.fs.dirname(arg[0]) .. "/lib.lua")
local MAY = {
  wrap = {}, row = { "wrap" }, inline = {}, code = {}, markdown = { "wrap", "row", "inline", "code" }, blocks = { "wrap", "row", "markdown", "inline", "code" },
  content = {}, flow = { "blocks", "content" },
  motion = {}, gate = { "motion" }, tinting = { "motion", "theme" }, theme = { "motion" },
  painter = {}, input = {}, levels = {}, text = {}, report = {}, scheduler = {},
  view = { "levels", "text", "flow", "gate", "motion", "painter", "tinting", "input" },
  init = { "content", "motion", "scheduler", "report", "view", "theme", "blocks" },
}
-- what each may ask of nvim; nothing listed: only text width and plain helpers
local WRITES = { "nvim_buf_set_lines", "nvim_buf_set_text", "nvim_buf_set_extmark", "winrestview", "nvim_win_set_cursor", "nvim__redraw", "nvim_win_set_buf", "setline", "vim%.cmd" }
local WINDOWS = { "nvim_win_", "nvim_buf_", "nvim_get_current_", "getwininfo", "vim%.bo", "vim%.wo" }
local TIME = { "hrtime", "defer_fn", "new_timer", "vim%.uv%.now", "os%.time", "os%.clock" }
local function code(name)
  local s = table.concat(vim.fn.readfile(T.root .. "/lua/engine/" .. name .. ".lua"), "\n")
  return (s:gsub("%-%-[^\n]*", ""))
end
local function none(names, words, except)
  for _, n in ipairs(names) do
    if not vim.list_contains(except, n) then
      for _, w in ipairs(words) do assert(not code(n):find(w), ("%s uses %s"):format(n, w)) end
    end
  end
end
local names = {}
for f in vim.fs.dir(T.root .. "/lua/engine") do names[#names + 1] = f:match("^(.*)%.lua$") end

T.done({
  { "each uses only what it may", function()
    for _, n in ipairs(names) do
      assert(MAY[n], n .. " isn't in the list")
      for used in code(n):gmatch('require%("engine%.?([%w_]*)"%)') do assert(vim.list_contains(MAY[n], used), n .. " uses " .. used) end
    end
  end },
  { "only the painter writes", function() none(names, WRITES, { "painter" }) end },
  { "only view and painter know windows", function() none(names, WINDOWS, { "view", "painter", "init", "text" }) end },
  { "time is handed in", function() none(names, TIME, { "scheduler", "flow", "report" }) end }, -- (flow: how long it has worked)
  { "looks come from outside", function() -- (all it may draw by itself: "…" where something was cut)
    for _, n in ipairs(names) do local s = code(n):gsub("…", "") assert(not s:find("[\128-\255]"), n .. " has signs of its own") end
  end },
  { "none is getting too big", function() for _, n in ipairs(names) do local k = select(2, code(n):gsub("\n", "")) assert(k < 320, n .. ": " .. k .. " lines") end end },
})

-- A real conversation on the engine, in your own nvim:   tests/show.sh [TRANSCRIPT.jsonl]
-- <CR> opens and closes what is under the cursor, p plays the last turn again, m the next way to move, q quits.
local root = vim.fs.dirname(vim.fs.dirname(vim.uv.fs_realpath(debug.getinfo(1, "S").source:sub(2))))
local engine = vim.env.HELLION_ENGINE or vim.uv.os_homedir() .. "/src/engine"
for name in pairs(package.loaded) do if name:find("^hellion") then package.loaded[name] = nil end end
package.path = table.concat({ root .. "/lua/?.lua", root .. "/lua/?/init.lua", engine .. "/lua/?.lua", engine .. "/lua/?/init.lua", package.path }, ";")
vim.opt.rtp:prepend(root)
vim.loader.enable(false)
require("hellion.markdown").highlights()
local talk, sync, passing, moves = require("hellion.ui.conversation"), require("hellion.ui.sync"), require("hellion.ui.passing"), require("hellion.ui.motion")
moves.setup("snappy")
local all = dofile(root .. "/tests/transcript.lua")(vim.env.TRANSCRIPT, 1e6, true)
local s = { items = all, open = {}, closed = {}, label = "claude", model = { name = "Opus", effort = "high" }, cwd = vim.fn.getcwd() }

vim.cmd("enew")
for k, v in pairs({ wrap = false, spell = false, list = false, foldenable = false, signcolumn = "no", colorcolumn = "", cursorline = true }) do vim.wo[k] = v end
local doc, before, view = require("engine").new(), {}, nil
local function draw(act)
  local after = vim.deepcopy(talk.describe(s))
  local changes = sync(before, after)
  doc:apply(act == "at once" and changes or passing(changes, before, after, act))
  before = after
end

local playing, way = nil, 1
local function play()
  if playing then return end
  local from = #all
  while from > 1 and all[from].kind ~= "user" do from = from - 1 end
  s.items = vim.list_slice(all, 1, from)
  s.working = true
  draw("at once") doc:to_end(view)
  local i, at, cur = from + 1, 1, nil
  playing = vim.uv.new_timer()
  playing:start(600, 50, vim.schedule_wrap(function()
    if not playing then return end
    local it = all[i]
    if not it then playing:close() playing, s.working = nil, nil draw() return end
    if it.kind == "text" or it.kind == "thought" then
      if not cur then cur = vim.tbl_extend("force", it, { text = "", live = true }) s.items[#s.items + 1] = cur end
      local e = math.min(#it.text, at + 12)
      e = it.text:find("%s", e) or #it.text
      cur.text, at = it.text:sub(1, e), e + 1
      if e >= #it.text then s.items[#s.items], i, at, cur = it, i + 1, 1, nil end
    elseif not cur then cur = vim.tbl_extend("force", it, {}) cur.output = nil s.items[#s.items + 1] = cur at = 1
    else at = at + 1 if at > 8 then s.items[#s.items], i, at, cur = it, i + 1, 1, nil end end
    draw()
  end))
end

view = doc:view({ follow = true, free = 0.25, keys = { ["<CR>"] = "toggle", p = "play", m = "move", q = "quit" }, on = function(e)
  if e.action == "quit" then vim.cmd("qa!") elseif e.action == "play" then play()
  elseif e.action == "move" then
    way = way % 4 + 1
    moves.setup(({ "snappy", "expressive", "minimal", "off" })[way])
    vim.notify(({ "snappy", "expressive", "minimal", "off" })[way])
  elseif e.node then
    local id = e.node:gsub("/.*", "")
    local of = id:match("^i%d+$") and all[tonumber(id:sub(2))]
    local t = of and of.kind == "user" and s.closed or s.open
    t[id] = not t[id] or nil
    draw("toggle")
  end
end })
draw("at once")
doc:to_end(view)
require("hellion.blank_rows").setup(view.buf)

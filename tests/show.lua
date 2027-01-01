-- A real conversation on the engine, in your own nvim:   tests/show.sh [TRANSCRIPT.jsonl]
-- <CR> opens and closes what is under the cursor, p plays the last turn again, m the next way to move, q quits.
local root = vim.fs.dirname(vim.fs.dirname(vim.uv.fs_realpath(debug.getinfo(1, "S").source:sub(2))))
local engine = vim.env.HELLION_ENGINE or vim.uv.os_homedir() .. "/src/engine"
for name in pairs(package.loaded) do if name:find("^hellion") then package.loaded[name] = nil end end
package.path = table.concat({ root .. "/lua/?.lua", root .. "/lua/?/init.lua", engine .. "/lua/?.lua", engine .. "/lua/?/init.lua", package.path }, ";")
vim.opt.rtp:prepend(root)
vim.loader.enable(false)
require("hellion.markdown").highlights()
local moves = require("hellion.ui.motion")
moves.setup("snappy")
local all = dofile(root .. "/tests/transcript.lua")(vim.env.TRANSCRIPT, 1e6, true)

vim.cmd("enew")
for k, v in pairs({ wrap = false, spell = false, list = false, foldenable = false, signcolumn = "no", colorcolumn = "", cursorline = true }) do vim.wo[k] = v end
local w, playing
local function play()
  if playing then return end
  local from = #all
  while from > 1 and all[from].kind ~= "user" do from = from - 1 end
  local items = vim.list_slice(all, 1, from)
  local began = os.time()
  w:show({ items = items, working = true, status = { state = "working", since = began, activity = "thinking" } }, "at once")
  w.doc:to_end(w.view)
  local i, at, cur = from + 1, 1, nil
  playing = vim.uv.new_timer()
  playing:start(600, 50, vim.schedule_wrap(function()
    if not playing then return end
    local it = all[i]
    if not it then playing:close() playing = nil return w:show({ working = false, status = { state = "done", took = os.time() - began } }) end
    if it.kind == "text" or it.kind == "thought" then
      if not cur then cur = vim.tbl_extend("force", it, { text = "", live = true }) items[#items + 1] = cur end
      at = math.min(#it.text, at + 12)
      while at < #it.text and it.text:byte(at + 1) >= 0x80 and it.text:byte(at + 1) < 0xC0 do at = at + 1 end
      cur.text = it.text:sub(1, at)
      if at >= #it.text then items[#items], i, at, cur = it, i + 1, 1, nil end
    elseif not cur then cur = vim.tbl_extend("force", it, {}) cur.output = nil items[#items + 1] = cur at = 1
    else at = at + 1 if at > 8 then items[#items], i, at, cur = it, i + 1, 1, nil end end
    w:show()
  end))
end

local WAYS, way = { "snappy", "expressive", "minimal", "off" }, 1
local function on(what, x)
  if what == "quit" then vim.cmd("qa!") elseif what == "play" then play()
  elseif what == "move" then way = way % #WAYS + 1 moves.setup(WAYS[way]) vim.notify(WAYS[way])
  elseif what == "send" then
    all[#all + 1] = { id = "sent" .. #all, kind = "user", ts = os.date("%H:%M"), text = x.text }
    w:show({ items = all }) w.doc:to_end(w.view)
    return true
  end
end
local s = require("hellion.ui.screen").new({ items = all, label = "claude", model = { name = "Opus", effort = "high" }, cwd = vim.fn.getcwd(), status = { state = "done", took = 83 },
  keys = { p = "play", m = "move", q = "quit" }, on = on, clip = require("hellion.clipboard"),
  commands = function() return { { name = "compact", desc = "Shorten the conversation", hint = "[what to keep]" }, { name = "clear", desc = "Begin anew" }, { name = "review", desc = "Look over the changes" } } end,
  facts = { name = "An old conversation", folder = vim.fn.getcwd(), branch = "master", model = "Opus", effort = "high", context = 41, limits = { { "5h", 23, os.time() + 7200 }, { "7d", 55, os.time() + 3e5 } } } })
w = s.talk
view = w.view -- (for tests that look in from outside)

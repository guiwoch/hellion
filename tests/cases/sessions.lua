-- Session launcher & resumer test: pins, areas, parks, H toggle, filter.
local root = vim.env.HELLION_ROOT
local fake = vim.env.HELLION_FAKE
local T = dofile(root .. "/tests/lib.lua")
local driver = vim.env.HELLION_AGENT or "acp"

package.path = root .. "/lua/?.lua;" .. root .. "/lua/?/init.lua;" .. package.path

-- Set up isolated Claude project dir + isolated sessions.json state
local tmp_proj = fake .. "/claude_projects/proj_a"
vim.fn.mkdir(tmp_proj, "p")
local state_file = fake .. "/sessions_state.json"
vim.env.HELLION_CLAUDE_DIRS = fake .. "/claude_projects"
vim.env.HELLION_SESSIONS_STATE = state_file
vim.env.HELLION_NO_AGY = "1"

local function write_sess(sid, cwd, title)
  local path = tmp_proj .. "/" .. sid .. ".jsonl"
  vim.fn.writefile({
    vim.json.encode({ type = "user", uuid = "u1", cwd = cwd, message = { role = "user", content = title } }),
    vim.json.encode({ type = "ai-title", aiTitle = title }),
  }, path)
end

write_sess("sess-pin", "/tmp/proj-one", "Important architecture work")
write_sess("sess-area", "/tmp/proj-two", "Fix login flow")
write_sess("sess-park", "/tmp/proj-three", "Old scratch experiment")
write_sess("sess-unfiled", "/tmp/proj-four", "Quick question")

-- Seed metadata via sessions.py set
local py = root .. "/sessions.py"
assert(vim.system({ "python3", py, "set", "claude", "sess-pin", "--pin", "1", "--area", "hellion", "--alias", "Pinned Core" }):wait().code == 0)
assert(vim.system({ "python3", py, "set", "claude", "sess-area", "--area", "work" }):wait().code == 0)
assert(vim.system({ "python3", py, "set", "claude", "sess-park", "--park", "1" }):wait().code == 0)

local picked = nil
local sessions_ui = require("hellion.sessions")
local ST = sessions_ui.open({
  standalone = true,
  root = root,
  cwd = "/tmp/proj-one",
  on_open = function(choice) picked = choice end,
})

T.wait(4000, function() return not ST.loading and #ST.sessions == 4 end, "launcher loaded 4 sessions")

local txt = T.text(ST.buf)
T.assert(txt:find("★ Pinned", 1, true), "missing Pinned section:\n" .. txt)
T.assert(txt:find("Pinned Core", 1, true), "missing renamed alias:\n" .. txt)
T.assert(txt:find("work", 1, true) and txt:find("Fix login flow", 1, true), "missing area section:\n" .. txt)
T.assert(txt:find("Unfiled", 1, true) and txt:find("Quick question", 1, true), "missing Unfiled section:\n" .. txt)
T.assert(not txt:find("Old scratch experiment", 1, true), "parked session should be hidden by default:\n" .. txt)
T.pass(driver .. ": launcher groups Pinned -> Areas -> Unfiled and hides Parked")

-- Press H to reveal Parked
T.keys("H")
T.wait(2000, function() return T.text(ST.buf):find("Old scratch experiment", 1, true) ~= nil end, "H reveals parked")
T.pass(driver .. ": H toggles Parked visibility")

-- Press n to open inline New session provider selector (zero floats!)
local wins_before = #vim.api.nvim_list_wins()
T.keys("n")
T.wait(2000, function() return T.text(ST.buf):find("Claude Code via ACP", 1, true) ~= nil end, "inline new session choices")
T.assert(#vim.api.nvim_list_wins() == wins_before, "new session opened a floating window")
T.keys("<Esc>")
T.wait(2000, function() return not T.text(ST.buf):find("Claude Code via ACP", 1, true) end, "Esc closes new prompt")
T.pass(driver .. ": inline New session prompt works with zero floats")

-- Press <CR> on Fix login flow -> triggers on_open with resume choice
T.goto_pat(ST.win, "Fix login flow")
T.keys("<CR>")
T.wait(2000, function() return picked ~= nil end, "on_open callback")
T.assert(picked.mode == "resume" and picked.id == "sess-area" and picked.provider == "claude" and picked.cwd == "/tmp/proj-two",
  "unexpected resume choice: " .. vim.inspect(picked))
T.pass(driver .. ": <CR> resumes selected session with its original cwd")

T.done()

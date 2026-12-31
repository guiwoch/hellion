-- Session launcher & resumer test: pins, Here and everywhere else, parks, H
-- toggle, filter, age and size, where the cursor is.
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
write_sess("sess-here", "/tmp/proj-two", "Fix login flow")
write_sess("sess-sub", "/tmp/proj-two/api/v1", "Subfolder work")
write_sess("sess-park", "/tmp/proj-three", "Old scratch experiment")
write_sess("sess-far", "/tmp/proj-two-other", "Quick question")

-- Seed metadata via sessions.py set
local py = root .. "/sessions.py"
assert(vim.system({ "python3", py, "set", "claude", "sess-pin", "--pin", "1", "--alias", "Pinned Core" }):wait().code == 0)
assert(vim.system({ "python3", py, "set", "claude", "sess-park", "--park", "1" }):wait().code == 0)

local picked = nil
local sessions_ui = require("hellion.sessions")
local ST = sessions_ui.open({
  standalone = true,
  root = root,
  cwd = "/tmp/proj-two/", -- (the slash at the end must not matter)
  on_open = function(choice) picked = choice end,
})

local function row() return vim.api.nvim_get_current_line() end
T.assert(row():find("+ New session", 1, true), "cursor should start on New session, is on: " .. row())
T.wait(4000, function() return not ST.loading and #ST.sessions == 5 end, "launcher loaded 5 sessions")
T.assert(row():find("+ New session", 1, true), "cursor left New session once loaded, is on: " .. row())
T.pass(driver .. ": the cursor starts, and stays, on New session")

local txt = T.text(ST.buf)
local function at(s) return txt:find(s, 1, true) or error("missing " .. s .. ":\n" .. txt) end
T.assert(at("★ Pinned") < at("Pinned Core") and at("Pinned Core") < at("Here · /tmp/proj-two"), "Pinned not first:\n" .. txt)
local far = at("Everywhere else")
T.assert(at("Fix login flow") < far and at("Subfolder work") < far, "Here lacks its sessions:\n" .. txt)
T.assert(at("Quick question") > far, "a folder that only shares the start of the name is not Here:\n" .. txt)
T.assert(at("./api/v1") < far and at("/tmp/proj-two-other") > far, "folders missing on rows:\n" .. txt)
T.assert(not txt:find("Old scratch experiment", 1, true), "parked session should be hidden by default:\n" .. txt)
T.pass(driver .. ": launcher groups Pinned -> Here -> Everywhere else and hides Parked")

for _, l in ipairs(vim.split(txt, "\n")) do
  if l:find("^    claude") then T.assert(l:find("claude · just now · 1 KB", 1, true), "no age and size: " .. l) end
end
T.pass(driver .. ": every session shows its age and size")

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
T.assert(picked.mode == "resume" and picked.id == "sess-here" and picked.provider == "claude" and picked.cwd == "/tmp/proj-two",
  "unexpected resume choice: " .. vim.inspect(picked))
T.pass(driver .. ": <CR> resumes selected session with its original cwd")

-- the home folder: only sessions started right in it are Here
vim.env.HOME = "/tmp/proj-two"
ST = sessions_ui.open({ standalone = true, root = root, cwd = "/tmp/proj-two", on_open = function() end })
T.wait(4000, function() return not ST.loading and #ST.sessions == 5 end, "launcher loaded in home")
txt = T.text(ST.buf)
T.assert(at("Fix login flow") < at("Everywhere else") and at("Subfolder work") > at("Everywhere else"), "home should not take its subfolders:\n" .. txt)
T.pass(driver .. ": in the home folder, Here is that folder alone")

-- a filter puts the cursor on its first match
vim.fn.input = function() return "subfolder" end
T.keys("/")
T.wait(2000, function() return row():find("Subfolder work", 1, true) ~= nil end, "cursor on the first match")
T.pass(driver .. ": / goes to the first match")

T.done()

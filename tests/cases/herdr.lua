-- In herdr, a Hellion pane is the agent "hellion", whatever the provider
-- (lua/hellion/integrations/herdr): Hellion reports its state, session and
-- title, and the provider runs without the herdr socket, its herdr calls
-- going through bin/herdr, which keeps them from speaking for Hellion's
-- pane and takes prompts, reads and waits for a Hellion pane to Hellion.
local root = vim.env.HELLION_ROOT
vim.env.FAKE_PROFILE = "agy" -- (its prompts answer "Got: <text>")
vim.env.HERDR_ENV, vim.env.HERDR_PANE_ID, vim.env.HERDR_SOCKET_PATH = "1", "w1:p1", "/tmp/fake-herdr.sock"
vim.env.HERDR_BIN_PATH = "/nonexistent/herdr" -- (the herdr on PATH, the fake, wins)
local T = dofile(root .. "/tests/lib.lua")
local api = vim.api
local fake = vim.env.HELLION_FAKE
local function log() return T.read_file(fake .. "/herdr.log") end

local bin = root .. "/lua/hellion/integrations/herdr/bin"
package.path = root .. "/lua/?.lua;" .. root .. "/lua/?/init.lua;" .. package.path
-- what the fake herdr answers about this pane and its tab
local function pane_json(status)
  vim.fn.writefile({ vim.json.encode({ result = { agent = { agent = "hellion", pane_id = "w1:p1", agent_status = status } } }) },
    fake .. "/herdr-agent-get.json")
  vim.fn.writefile({ vim.json.encode({ result = { pane = { pane_id = "w1:p1", tab_id = "w1:t1", cwd = "/x/work",
    agent_status = status, tokens = { rpc = vim.v.servername } } } }) }, fake .. "/herdr-pane-get.json")
end
local function tab_label(label)
  vim.fn.writefile({ vim.json.encode({ result = { tab = { tab_id = "w1:t1", label = label } } }) }, fake .. "/herdr-tab-get.json")
end
pane_json("idle")
tab_label("[1] work › bash") -- (herdr's own name)
require("hellion.integrations").load()
local S = T.start_hellion(root)
local tw, tb = T.win("Hellion transcript")
local cw, cb = T.win("Hellion compose")
T.assert(tw and tb and cw and cb, "windows not ready")
T.wait(5000, function() return S.acp and S.acp.session_id ~= nil end, "acp session_id")
local sid = S.acp.session_id

-- 1. Hellion reports itself, with the session and provider as tokens
T.wait(2000, function() return log():find("report-agent w1:p1 --source hellion --agent hellion --state idle", 1, true) end,
  "idle report as hellion")
T.wait(2000, function() return log():find("--token session=" .. sid .. " --token provider=fake-acp", 1, true) end,
  "session and provider tokens")
T.assert(log():find("#sock=/tmp/fake-herdr.sock", 1, true), "Hellion's reports should go to the pane's socket")
T.wait(2000, function() return log():find("--display-agent h*fake-acp", 1, true) end, "shown as h*<provider>")
T.pass("Hellion reports itself to herdr, with its session and provider")
T.wait(2000, function() return log():find("-- hellion " .. sid, 1, true) end, "resume command reported")
T.assert(log():find("report-agent-session w1:p1 --source hellion --agent hellion", 1, true), "session report missing")
T.pass("herdr is told to resume the pane with `hellion <session>` after a restart")

-- 2. The provider runs without the socket, Hellion's herdr first on PATH
local env = vim.json.decode(T.read_file(fake .. "/env.json"))
T.assert(env.HERDR_SOCKET_PATH == nil, "the provider got HERDR_SOCKET_PATH (its herdr hooks would claim the pane)")
T.assert(env.HELLION_HERDR_SOCKET == "/tmp/fake-herdr.sock", "the socket should be kept for bin/herdr")
T.assert(env.HERDR_PANE_ID == "w1:p1" and env.HERDR_ENV == "1", "the provider lost the pane's herdr context")
T.assert(env.HERDR_BIN_PATH == bin .. "/herdr", "HERDR_BIN_PATH should be Hellion's herdr")
T.assert(vim.startswith(env.PATH, bin .. ":"), "Hellion's herdr should come first on the provider's PATH")
T.pass("the provider runs without the socket, through Hellion's herdr")

-- 3. bin/herdr: everything but speaking for Hellion's pane, on the right socket
env.HELLION_FAKE = fake -- (where the fake herdr logs)
local function shim(args)
  local cmd = { bin .. "/herdr" }
  vim.list_extend(cmd, args)
  return vim.system(cmd, { env = env, clear_env = true, text = true }):wait()
end
local before = log()
T.assert(shim({ "pane", "report-agent", "w1:p1", "--source", "herdr:claude", "--agent", "claude", "--state", "working" }).code == 0,
  "a refused report should still succeed quietly")
T.assert(shim({ "pane", "report-metadata", "--current", "--source", "x", "--title", "t" }).code == 0, "--current")
-- (only those two: Hellion's own calls from its start may still be landing)
local dropped = log():sub(#before + 1)
T.assert(not dropped:find("herdr:claude", 1, true) and not dropped:find("--current", 1, true),
  "an agent's report for Hellion's pane reached herdr:\n" .. dropped)
shim({ "agent", "list" })
shim({ "pane", "report-agent", "w1:p9", "--source", "x", "--agent", "x", "--state", "idle" })
local after = log():sub(#before + 1)
T.assert(after:find("agent list #sock=/tmp/fake-herdr.sock", 1, true), "agent list should pass, on the pane's socket")
T.assert(after:find("report-agent w1:p9", 1, true), "a report for another pane should pass")
T.pass("bin/herdr passes everything but reports for Hellion's pane")

-- 4. The tab's name: new session, first message, the agent's title, your alias
T.wait(2000, function() return vim.o.title and vim.o.titlestring == "new session" end, "new session as title")
api.nvim_buf_set_lines(cb, 0, -1, false, { "first   message here" })
S.send()
T.wait(3000, function() return S.effective() == "idle" and T.find_line(tb, "Got: first") ~= nil end, "turn 1")
T.assert(vim.o.titlestring == "first message here", "first message as title, got " .. vim.o.titlestring)
api.nvim_buf_set_lines(cb, 0, -1, false, { "give it a title, 100%" })
S.send()
T.wait(3000, function() return vim.o.titlestring == "The agent's title" end, "the agent's title")
vim.system({ "python3", root .. "/sessions.py", "set", "fake-acp", sid, "--alias", "My 50% alias" }):wait()
S.acp.lookup_title()
T.wait(3000, function() return vim.o.titlestring == "My 50%% alias" end, "the alias, % escaped")
T.wait(2000, function() return log():find("--title My 50% alias", 1, true) end, "the title reported as metadata")
T.assert(log():find("tab rename w1:t1 new session", 1, true), "the tab was not named after the session")
T.wait(2000, function() return log():find("tab rename w1:t1 My 50% alias", 1, true) end, "the tab renamed with the title")
tab_label("[1] Mine") -- (you named it)
vim.system({ "python3", root .. "/sessions.py", "set", "fake-acp", sid, "--alias", "Other" }):wait()
S.acp.lookup_title()
T.wait(3000, function() return vim.o.titlestring == "Other" end, "the new alias")
vim.wait(500)
T.assert(not log():find("tab rename w1:t1 Other", 1, true), "Hellion renamed a tab you named")
tab_label("[1] My 50% alias") -- (Hellion's name again, for the release below)
T.pass("the title: new session, then first message, the agent's title, your alias; the tab named with it alone, unless you named it")

-- 5. bin/herdr takes prompts, reads and waits for a Hellion pane to it
T.assert(log():find("--token rpc=" .. vim.v.servername, 1, true), "no rpc token for bin/herdr")
-- (asynchronous: bin/herdr calls back into this nvim)
local function shim_async(args)
  local res
  local cmd = { bin .. "/herdr" }
  vim.list_extend(cmd, args)
  vim.system(cmd, { env = env, clear_env = true, text = true }, function(r) res = r end)
  T.wait(15000, function() return res ~= nil end, "bin/herdr " .. table.concat(args, " "))
  return res
end
api.nvim_buf_set_lines(cb, 0, -1, false, { "my draft" })
local r = shim_async({ "agent", "prompt", "w1:p1", "hello from outside" })
T.assert(r.code == 0, "prompt failed: " .. (r.stderr or ""))
T.wait(3000, function() return T.find_line(tb, "Got: hello from outside") ~= nil end, "the prompt reached the agent")
T.assert(api.nvim_buf_get_lines(cb, 0, -1, false)[1] == "my draft", "the prompt took the draft in the compose box")
T.assert(not log():find("send-text", 1, true) and not log():find("agent prompt", 1, true),
  "the prompt went to herdr as keys")
T.pass("agent prompt to a Hellion pane arrives as a message, the draft kept")
T.wait(3000, function() return S.effective() == "idle" end, "idle")

r = shim_async({ "agent", "read", "w1:p1", "--lines", "40" })
T.assert(r.code == 0 and r.stdout:find("Got: hello from outside", 1, true), "read: " .. (r.stdout or "") .. (r.stderr or ""))
T.pass("agent read of a Hellion pane gives the transcript")

pane_json("blocked")
r = shim_async({ "agent", "prompt", "w1:p1", "while blocked" })
T.assert(r.code == 1 and r.stderr:find("agent_blocked", 1, true), "a blocked Hellion should refuse a prompt")
pane_json("idle")
r = shim_async({ "agent", "wait", "w1:p1", "--until", "done", "--timeout", "500" })
T.assert(r.code == 1 and r.stderr:find('"timeout"', 1, true), "wait should time out: " .. (r.stderr or ""))
pane_json("done")
r = shim_async({ "agent", "wait", "w1:p1", "--until", "done", "--timeout", "3000" })
T.assert(r.code == 0, "wait should end on done: " .. (r.stderr or ""))
T.pass("agent wait and a blocked Hellion behave as herdr's")

-- 6. The launcher's sessions open in other tabs: Hellion's by token, a
-- plain agent's by herdr's session, this pane's own left out
vim.fn.writefile({ vim.json.encode({ result = { panes = {
  { pane_id = "w1:p1", tab_id = "w1:t1", agent = "hellion", tokens = { session = "own" } },
  { pane_id = "w1:p2", tab_id = "w1:t2", agent = "hellion", agent_status = "working", tokens = { session = "S-hellion" } },
  { pane_id = "w1:p3", tab_id = "w1:t3", agent_status = "idle", tokens = { session = "S-released" } },
  { pane_id = "w1:p4", tab_id = "w1:t4", agent = "claude", agent_status = "done", agent_session = { value = "S-claude" } },
} } }) }, fake .. "/herdr-pane-list.json")
local live
require("hellion.events").emit("live_sessions", function(l) live = l end)
T.wait(3000, function() return live ~= nil end, "live sessions")
T.assert(live["S-hellion"] and live["S-hellion"].status == "working", "Hellion's session in another tab not found")
T.assert(live["S-claude"] and live["S-claude"].status == "done", "a plain Claude's session not found")
T.assert(not live.own and not live["S-released"], "this pane's own, or a released pane's, counted as live")
live["S-hellion"].focus()
T.wait(2000, function() return log():find("tab focus w1:t2", 1, true) end, "focus the tab")
T.pass("the launcher learns from herdr which sessions are open in other tabs")

-- 7. On exit the pane is released
vim.api.nvim_exec_autocmds("VimLeavePre", {}) -- (as on exit)
T.assert(log():find("release-agent w1:p1 --source hellion --agent hellion", 1, true), "no release on exit")
T.assert(log():find("--clear-token session --clear-token provider --clear-token rpc", 1, true),
  "the tokens outlived the release")
T.assert(log():find("tab rename w1:t1  #sock", 1, true), "the tab's name was not given back")
T.assert(log():find("--clear-display-agent", 1, true), "the shown name outlived the release")
T.pass("Hellion releases the pane on exit")

T.done()

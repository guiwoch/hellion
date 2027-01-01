-- Hellion in herdr. To herdr, a Hellion pane is one agent: Hellion. It
-- reports its own state, title and session, whatever provider runs behind
-- it, and the provider is kept from speaking for the pane: providers' own
-- herdr integrations (Claude's and codex's hooks) would claim it as theirs,
-- after which herdr drops every report from Hellion.
--
-- The providers still use herdr (the herdr skill, reading and prompting
-- other agents) through bin/herdr here, Hellion's herdr in front of the
-- real one. herdr itself can't prompt an agent it didn't detect (it says
-- "not an active named agent"), so bin/herdr takes `agent prompt`, `read`
-- and `wait` aimed at a Hellion pane to that Hellion, over its nvim server
-- (M.remote): a prompt arrives as a message, not as keys typed into nvim.
local events = require("hellion.events")
local M = {}

local SOURCE, AGENT = "hellion", "hellion"
local here = vim.fs.dirname(vim.uv.fs_realpath(debug.getinfo(1, "S").source:sub(2)))

-- captured once: the provider env below must not lose them on hot reload
local pane = vim.env.HERDR_PANE_ID
local socket = vim.env.HERDR_SOCKET_PATH
if not socket or socket == "" then socket = vim.env.HELLION_HERDR_SOCKET end
-- (the herdr on PATH first: the tests put a fake one there)
local real_bin = vim.fn.exepath("herdr")
if real_bin == "" then real_bin = vim.env.HERDR_BIN_PATH or "" end

-- Whether Hellion runs in that pane. HERDR_PANE_ID is only inherited: a
-- program started from a herdr pane (the Herdr app opened from one) hands
-- it to every terminal it opens, and a Hellion there would speak for a pane
-- running something else, or one closed since. herdr names the pane's shell;
-- Hellion must be under it. Without that proof (no such pane, no answer, a
-- herdr that can't say) it is not in the pane.
local function in_pane()
  local r = vim.system({ real_bin, "pane", "process-info", "--pane", pane },
    { text = true, env = { HERDR_SOCKET_PATH = socket } }):wait(3000)
  local ok, d = pcall(vim.json.decode, r.stdout or "")
  local shell = ok and type(d) == "table" and vim.tbl_get(d, "result", "process_info", "shell_pid") or nil
  if type(shell) ~= "number" then return false end
  local parent = {}
  local ps = vim.system({ "ps", "-axo", "pid=,ppid=" }, { text = true }):wait(1000)
  for p, pp in (ps.stdout or ""):gmatch("(%d+)%s+(%d+)") do parent[tonumber(p)] = tonumber(pp) end
  local p = vim.fn.getpid()
  for _ = 1, 64 do
    if p == shell then return true end
    p = parent[p]
    if not p or p <= 1 then return false end
  end
  return false
end

local function active()
  return vim.env.HERDR_ENV == "1" and pane ~= nil and pane ~= "" and real_bin ~= "" and in_pane()
end

-- herdr keeps only reports numbered above the last one it took; the clock
-- in microseconds orders them across restarts and hot reloads too
local last_seq = 0
local function seq()
  local s, us = vim.uv.gettimeofday()
  last_seq = math.max(last_seq + 1, s * 1000000 + us)
  return string.format("%d", last_seq)
end

local function run(args)
  local cmd = { real_bin }
  vim.list_extend(cmd, args)
  -- (asynchronous: the numbers keep late answers from going back in time)
  return vim.system(cmd, { env = { HERDR_SOCKET_PATH = socket } })
end

local function metadata(args)
  local cmd = { "pane", "report-metadata", pane, "--source", SOURCE, "--agent", AGENT,
    "--applies-to-source", SOURCE, "--seq", seq() }
  vim.list_extend(cmd, args)
  return run(cmd)
end

local cur = {} -- what herdr was last told: state, session, provider, title

-- How herdr brings the pane back after it restarts: `hellion <session>`,
-- so the tab returns as Hellion and not as the provider's own CLI (herdr
-- would resume a pane it saw as Claude with `claude --resume`). It keeps
-- the last one reported, so every report carries it.
local function resume_args()
  if not cur.session or cur.session == "" then return {} end
  -- on another account than the default, resume on that one
  local acct = require("hellion.accounts").current(cur.provider)
  if acct and not acct.is_default then
    return { "--agent-session-id", cur.session, "--", "hellion", "-a", require("hellion.accounts").arg(acct), cur.session }
  end
  return { "--agent-session-id", cur.session, "--", "hellion", cur.session }
end

-- state: idle, working or blocked
local function state(st)
  local first = not cur.state
  cur.state = st
  local cmd = { "pane", "report-agent", pane, "--source", SOURCE, "--agent", AGENT, "--state", st, "--seq", seq() }
  vim.list_extend(cmd, resume_args())
  run(cmd)
  if first then
    -- what an earlier Hellion in the pane left, if it was killed; and where
    -- this one takes prompts and reads (bin/herdr)
    metadata({ "--clear-token", "session", "--clear-token", "provider", "--token", "rpc=" .. vim.v.servername })
  end
end

-- the session and provider behind the pane, as tokens: the launcher finds
-- a session open in another tab by its session token, for every provider
-- (herdr keeps session ids only from its own integrations)
-- What herdr shows for the pane: the title, and the agent as h*<provider>
-- (h*claude, h*agy), Hellion's mark and what runs behind it. herdr takes
-- them as one: a report with one clears the other, so both go every time.
local function shown()
  local args = {}
  if cur.title then vim.list_extend(args, { "--title", cur.title }) else args[#args + 1] = "--clear-title" end
  if cur.provider and cur.provider ~= "" then vim.list_extend(args, { "--display-agent", "h*" .. cur.provider })
  else args[#args + 1] = "--clear-display-agent" end
  metadata(args)
end

local function session(sid, provider)
  if sid == cur.session and provider == cur.provider then return end
  cur.session, cur.provider = sid, provider
  if not cur.state then state("idle") end -- (metadata needs the pane held)
  if sid and sid ~= "" then
    local cmd = { "pane", "report-agent-session", pane, "--source", SOURCE, "--agent", AGENT, "--seq", seq() }
    vim.list_extend(cmd, resume_args())
    run(cmd)
  end
  local args = {}
  if sid and sid ~= "" then vim.list_extend(args, { "--token", "session=" .. sid })
  else vim.list_extend(args, { "--clear-token", "session" }) end
  if provider and provider ~= "" then vim.list_extend(args, { "--token", "provider=" .. provider }) end
  metadata(args)
  shown()
end

-- herdr's answer to a query, decoded (cb gets its result, or {})
local function query(args, cb)
  local cmd = { real_bin }
  vim.list_extend(cmd, args)
  local function decode(r)
    local ok, d = pcall(vim.json.decode, r.stdout or "")
    return ok and type(d) == "table" and type(d.result) == "table" and d.result or {}
  end
  if not cb then return decode(vim.system(cmd, { text = true, env = { HERDR_SOCKET_PATH = socket } }):wait(1000)) end
  vim.system(cmd, { text = true, env = { HERDR_SOCKET_PATH = socket } }, vim.schedule_wrap(function(r) cb(decode(r)) end))
end

-- The tab's name is the session's title alone: herdr's own would be
-- "folder › title" anywhere but home, and has no setting against it.
-- Hellion names the tab only while its name is herdr's (a shell's, nvim's,
-- "folder › …") or the one Hellion gave; a name you gave it stays. On exit
-- the name goes back ("" gives herdr's own again).
local named, last_title -- the name Hellion gave; the title before this one
local PROCS = { bash = true, zsh = true, sh = true, fish = true, nvim = true }
local function ours(label, cwd)
  label = label:gsub("^%[%d+%] ", "")
  if label == "" or label == named or label == last_title or PROCS[label] then return true end
  local folder = cwd and cwd:match("([^/]+)/*$")
  return folder ~= nil and label:sub(1, #folder + 5) == folder .. " › "
end
local function name_tab(text, sync)
  local function with_pane(p)
    if not (p.tab_id) then return end
    local function with_tab(t)
      if not ours(vim.tbl_get(t, "tab", "label") or "", p.cwd) then return end
      local r = run({ "tab", "rename", p.tab_id, text })
      if sync then r:wait(500) end
      named = text ~= "" and text or nil
    end
    if sync then return with_tab(query({ "tab", "get", p.tab_id })) end
    query({ "tab", "get", p.tab_id }, with_tab)
  end
  if sync then return with_pane(query({ "pane", "get", pane }).pane or {}) end
  query({ "pane", "get", pane }, function(r) with_pane(r.pane or {}) end)
end

local function title(text)
  if not cur.state then state("idle") end -- (Hellion is the agent from the launcher on)
  cur.title = text
  shown()
  name_tab(text)
  last_title = text
end

-- on exit: the pane is a shell again, the tab herdr's to name
local function release()
  if not cur.state then return end
  cur = {}
  pcall(function() -- (herdr keeps tokens past a release)
    if named then name_tab("", true) end
    metadata({ "--clear-token", "session", "--clear-token", "provider", "--clear-token", "rpc",
      "--clear-title", "--clear-display-agent" }):wait(500)
    run({ "pane", "release-agent", pane, "--source", SOURCE, "--agent", AGENT, "--seq", seq() }):wait(500)
  end)
end

-- The environment a provider runs in. Without HERDR_SOCKET_PATH, herdr's
-- integration hooks stay quiet; the herdr command the agent calls is
-- Hellion's (bin/herdr), which puts the socket back, so the agent keeps all
-- of herdr except speaking for this pane.
local function provider_env(env)
  env.HERDR_SOCKET_PATH = nil
  env.HELLION_HERDR_SOCKET = socket
  env.HELLION_HERDR_BIN = real_bin
  env.HERDR_BIN_PATH = here .. "/bin/herdr"
  env.PATH = here .. "/bin:" .. (env.PATH or "")
  return env
end

-- The launcher's sessions open in other herdr tabs: Hellion's by their
-- session token (only while Hellion holds the pane: tokens outlive a
-- release), plain agents' (Claude in a tab of its own) by the session herdr
-- knows. This pane's own is left out.
local function live_sessions(cb)
  vim.system({ real_bin, "pane", "list" }, { text = true, env = { HERDR_SOCKET_PATH = socket } }, function(res)
    local live = {}
    local ok, data = pcall(vim.json.decode, res.stdout or "")
    local panes = ok and type(data) == "table" and vim.tbl_get(data, "result", "panes") or {}
    for _, p in ipairs(panes) do
      local sid = p.agent == AGENT and vim.tbl_get(p, "tokens", "session")
        or vim.tbl_get(p, "agent_session", "value")
      if type(sid) == "string" and sid ~= "" and p.pane_id ~= pane then
        local tab = p.tab_id
        live[sid] = { status = p.agent_status or "live", where = "in another herdr tab",
          focus = tab and function() run({ "tab", "focus", tab }) end or nil }
      end
    end
    cb(live)
  end)
end

local viewer -- the session viewer's state (S), once one runs

-- herdr's context, inherited from a pane Hellion isn't in: the provider
-- (and its herdr hooks) must not have it either
local INHERITED = { "HERDR_ENV", "HERDR_PANE_ID", "HERDR_TAB_ID", "HERDR_WORKSPACE_ID", "HERDR_SOCKET_PATH" }
local function without_herdr(env)
  for _, k in ipairs(INHERITED) do env[k] = nil end
  return env
end

M.live_sessions = live_sessions

function M.setup()
  if not active() then
    if pane and pane ~= "" then events.on("provider_env", without_herdr) end
    return
  end
  events.on("viewer", function(S) viewer = S end)
  events.on("state", state)
  events.on("session", session)
  events.on("title", title)
  events.on("provider_env", provider_env)
  events.on("live_sessions", live_sessions)
  vim.api.nvim_create_autocmd("VimLeavePre", { callback = release })
  local t = require("hellion.title").get()
  if t then title(t) end
end

-- What bin/herdr asks of this Hellion, as JSON in the file at `path`:
--   {op = "prompt", text = "..."}  sent as your own message would be,
--                                  your draft in the compose box left alone
--   {op = "read", lines = N}       the transcript's last N lines
-- The answer is JSON: {ok = true, ...} or {error = {code, message}}.
function M.remote(path)
  local function fail(code, message) return vim.json.encode({ error = { code = code, message = message } }) end
  local ok, req = pcall(function() return vim.json.decode(table.concat(vim.fn.readfile(path), "\n")) end)
  if not ok or type(req) ~= "table" then return fail("invalid_request", "unreadable request") end
  local S = viewer
  if not (S and S.buf and vim.api.nvim_buf_is_valid(S.buf)) then
    return fail("agent_not_ready", "Hellion has no session open (the launcher is up)")
  end
  if req.op == "prompt" then
    local text = vim.trim(tostring(req.text or ""))
    if text == "" then return fail("invalid_request", "empty prompt") end
    if S.receive and S.receive(text) then return vim.json.encode({ ok = true }) end
    return fail("agent_not_ready", "Hellion could not send it (no session yet, or it is waiting on a question)")
  elseif req.op == "read" then
    local lines = vim.api.nvim_buf_get_lines(S.buf, 0, -1, false)
    while #lines > 0 and lines[#lines]:match("^%s*$") do table.remove(lines) end
    local n = tonumber(req.lines) or 120
    return vim.json.encode({ ok = true, text = table.concat(vim.list_slice(lines, math.max(1, #lines - n + 1)), "\n") })
  end
  return fail("invalid_request", "unknown op " .. tostring(req.op))
end

return M

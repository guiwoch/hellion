-- Native ACP (Agent Client Protocol) JSON-RPC 2.0 driver over stdio.
-- Works uniformly across `agy acp`, `claude-agent-acp`, `codex-acp`, etc.
-- Provides full Hellion UI parity: structured diffs, shell program tags,
-- inline permission cards, native floating pickers (model/mode/session),
-- rewind with code checkpoints from edit tools, hot-reload session resume, and optional
-- events for integrations (hellion.events).
local api = vim.api
local picker = require("hellion.picker")
local accounts = require("hellion.accounts")
local checkpoints = require("hellion.checkpoints")
local shell_edits = require("hellion.shell_edits")
local events = require("hellion.events")

local M = { name = "acp", in_process = true, live_status = true }

function M.settings_state(S)
  local acp = S.acp
  if not acp then return nil end
  local config = {}
  for _, o in pairs(acp.config or {}) do
    if o.id and o.currentValue ~= nil then config[o.id] = o.currentValue end
  end
  local model = acp.models and acp.models.currentModelId or nil
  local mode = acp.modes and acp.modes.currentModeId or nil
  local anim_preset = S.anim and S.anim.cfg and S.anim.cfg.preset or nil
  local anim_stream = S.anim and S.anim.cfg and S.anim.cfg.stream and S.anim.cfg.stream.mode or nil
  local anim_thought = S.anim and S.anim.cfg and S.anim.cfg.fold and S.anim.cfg.fold.thought_style or nil
  if not next(config) and not model and not mode and S.thought_bottom == nil and S.thought_live == nil and not anim_preset then return nil end
  return { config = next(config) and config or nil, model = model, mode = mode,
    thought_bottom = S.thought_bottom, thought_live = S.thought_live,
    anim_preset = anim_preset, anim_stream = anim_stream, anim_thought = anim_thought }
end

function M.session_id(S) return S.acp and S.acp.session_id or nil end
local NULL_IS_NIL = { luanil = { object = true, array = true } }
local uid_seq = 0
local function next_uid(prefix)
  uid_seq = uid_seq + 1
  return prefix .. tostring(uid_seq)
end

local TOOL_NAMES = {
  run_command = "Bash", bash = "Bash", terminal = "Bash",
  read_file = "Read", view_file = "Read",
  edit_file = "Edit", replace_file_content = "Edit", multi_replace_file_content = "Edit",
  write_file = "Write", write_to_file = "Write",
  search_web = "WebSearch",
  invoke_subagent = "Agent",
}

local SH_SKIP = {
  cd = 1, echo = 1, printf = 1, export = 1, set = 1, ["true"] = 1, ["false"] = 1,
  [":"] = 1, ["local"] = 1, ["for"] = 1, done = 1, fi = 1, esac = 1, case = 1,
  ["in"] = 1, ["else"] = 1, ["return"] = 1, exit = 1, test = 1, ["["] = 1,
  ["[["] = 1, ["{"] = 1, ["}"] = 1, wait = 1, read = 1, shift = 1, unset = 1,
  source = 1, ["."] = 1, eval = 1, exec = 1, trap = 1, ["break"] = 1, continue = 1,
}
local SH_LEAD = {
  ["do"] = 1, ["then"] = 1, elif = 1, ["if"] = 1, ["while"] = 1, ["until"] = 1,
  ["!"] = 1, sudo = 1, time = 1, nohup = 1, env = 1, command = 1, builtin = 1,
  xargs = 1, timeout = 1, nice = 1, stdbuf = 1,
}

local function shell_programs(cmd)
  if type(cmd) ~= "string" or cmd == "" then return nil end
  local text = cmd:gsub("'[^']*'", "''"):gsub('"(.-)"', "''")
  local out, seen = {}, {}
  for seg in text:gmatch("[^;&|\n(`)]+") do
    local words = {}
    for w in seg:gmatch("%S+") do words[#words + 1] = w end
    local i = 1
    while words[i] and (SH_LEAD[words[i]] or words[i]:match("^%w+=") or words[i]:match("^%-") or words[i]:match("^%d+$")) do
      i = i + 1
    end
    local w = words[i] and vim.fn.fnamemodify(words[i], ":t")
    if w and w ~= "" and not SH_SKIP[w] and w:match("^[%w%.%+%-%_]+$") and not w:match("^%-") and not seen[w] then
      seen[w] = true
      out[#out + 1] = w
    end
  end
  return #out > 0 and out or nil
end

local function unified_diff(path, old_text, new_text)
  local ok, raw = pcall(vim.diff, old_text or "", new_text or "", { result_type = "unified", ctxlen = 2 })
  if not ok or type(raw) ~= "string" or raw == "" then return nil, 0, 0 end
  local hunks, cur, old_s, new_s = {}, nil, 1, 1
  local add_n, rm_n = 0, 0
  for _, l in ipairs(vim.split(raw, "\n", { plain = true })) do
    local os_s, ns_s = l:match("^@@ %-(%d+),?%d* %+(%d+),?%d* @@")
    if os_s then
      if cur and #cur > 0 then hunks[#hunks + 1] = { old = old_s, new = new_s, lines = cur } end
      old_s, new_s, cur = tonumber(os_s), tonumber(ns_s), {}
    elseif cur and l ~= "" and not l:match("^\\ No newline") then
      cur[#cur + 1] = l
      if l:sub(1, 1) == "+" then add_n = add_n + 1
      elseif l:sub(1, 1) == "-" then rm_n = rm_n + 1 end
    end
  end
  if cur and #cur > 0 then hunks[#hunks + 1] = { old = old_s, new = new_s, lines = cur } end
  if #hunks == 0 then return nil, 0, 0 end
  return { { file = path or "", hunks = hunks } }, add_n, rm_n
end

local function extract_diffs(u)
  local diffs, add_n, rm_n = {}, 0, 0
  local function add(path, old, new)
    local d, a, r = unified_diff(path or "", old or "", new or "")
    if d then
      diffs[#diffs + 1] = d[1]
      add_n, rm_n = add_n + a, rm_n + r
    end
  end
  for _, c in ipairs(u.content or {}) do
    if type(c) == "table" and c.type == "diff" then add(c.path, c.oldText, c.newText) end
  end
  if #diffs == 0 and type(u.rawInput) == "table" then
    local inp = u.rawInput
    if inp.Target and inp.Replacement then
      add(inp.Path, inp.Target, inp.Replacement)
    elseif type(inp.Edits) == "table" then -- agy: several edits to one file
      for _, ed in ipairs(inp.Edits) do
        if type(ed) == "table" and ed.Target and ed.Replacement then add(inp.Path, ed.Target, ed.Replacement) end
      end
    elseif inp.old_string and inp.new_string then
      add(inp.file_path, inp.old_string, inp.new_string)
    end
  end
  return #diffs > 0 and diffs or nil, add_n, rm_n
end

-- what the agent is doing, for whoever listens (hellion.events); the
-- session goes with it, so a listener that came late still knows it
local function report_state(provider, state, sid, kind)
  events.emit("state", state, kind)
  events.emit("session", sid, provider)
end

function M.commands(S)
  return S.acp_commands or {}
end

-- _meta for one of Hellion's adapter extensions, when the agent has it
local function acp_ext_meta(S, ext, payload)
  if S.acp and S.acp.ext and S.acp.ext[ext] then return { hellion = payload } end
end

local MAX_ATTACH_BYTES = 262144

-- Resolve @file mentions in a prompt and attach readable local files as ACP
-- embedded text resources (standard ACP; claude-agent-acp turns them into
-- <context ref="..."> blocks).
local function attach_file_mentions(prompt, text, cwd)
  if type(text) ~= "string" or not text:find("@", 1, true) then return end
  local seen = {}
  local pos = 1
  while true do
    local s, e, raw = text:find("@([^%s,;:%)%]%}\"'`]+)", pos)
    if not s then break end
    pos = e + 1
    local prev = s > 1 and text:sub(s - 1, s - 1) or ""
    if prev == "" or prev:match("[%s%(%[%{]") then
      local cand = raw
      local function resolve(p)
        if p == "" then return nil end
        if p:sub(1, 2) == "~/" and vim.env.HOME then p = vim.env.HOME .. p:sub(2) end
        if p:sub(1, 1) ~= "/" then p = (cwd or vim.fn.getcwd()) .. "/" .. p end
        local st = vim.uv.fs_stat(p)
        return (st and st.type == "file" and st.size <= MAX_ATTACH_BYTES) and p or nil
      end
      local full = resolve(cand)
      if not full and cand:match("[%.,%?!:]+$") then
        full = resolve((cand:gsub("[%.,%?!:]+$", "")))
      end
      if full then
        local real = vim.uv.fs_realpath(full) or full
        if not seen[real] then
          seen[real] = true
          local f = io.open(real, "rb")
          if f then
            local content = f:read("*a")
            f:close()
            if content and not content:find("\0", 1, true) then
              prompt[#prompt + 1] = {
                type = "resource",
                resource = { uri = vim.uri_from_fname(real), text = content },
              }
            end
          end
        end
      end
    end
  end
end

local STOP_ERROR = {
  refusal = "refused",
  max_tokens = "max tokens reached",
  max_turn_requests = "turn limit reached",
}

local function prompt_error(err)
  if not err then return nil end
  local msg = type(err.message) == "string" and vim.trim(err.message) or ""
  if (msg == "" or msg == "Internal error") and type(err.data) == "table" then
    local d = err.data.details or err.data.message or err.data.error
    if type(d) == "string" and vim.trim(d) ~= "" then msg = vim.trim(d) end
  elseif (msg == "" or msg == "Internal error") and type(err.data) == "string" and vim.trim(err.data) ~= "" then
    msg = vim.trim(err.data)
  end
  if msg == "" then msg = "error" end
  return (msg:gsub("%s*\n%s*", " · "))
end

function M.send(S, segs, images, _)
  if not (S.acp and S.acp.session_id) then
    vim.notify("ACP session not ready yet", vim.log.levels.WARN)
    return false
  end
  local acp = S.acp
  local list = acp.main

  -- what the transcript shows: your text with its [Image #N] markers (and
  -- pasted segments wrapped as <pasted_content> so render.lua draws them with
  -- the pasted label and │ bar, matching Claude's .jsonl), plus images for <leader>ap
  local shown, display, pics, pid = {}, {}, {}, 0
  for _, seg in ipairs(segs) do
    shown[#shown + 1] = seg[1]
    if seg[2] and not seg[1]:match("^%s*%[Image #%d+%]%s*$") and vim.trim(seg[1]) ~= "" then
      pid = pid + 1
      display[#display + 1] = ('\n<pasted_content id="%d">\n%s\n</pasted_content id="%d">\n'):format(
        pid, vim.trim(seg[1]), pid)
    else
      display[#display + 1] = seg[1]
    end
  end
  for n in table.concat(shown):gmatch("%[Image #(%d+)%]") do
    if images[tonumber(n)] then pics[#pics + 1] = images[tonumber(n)] end
  end
  local text = vim.trim(table.concat(shown))
  local display_text = vim.trim(table.concat(display))
  if text == "" then return false end

  if acp.local_slash and acp.local_slash(text) then
    return true
  end

  -- !command shell mode: run locally in cwd, show in transcript, and pass
  -- the output as context on the next user prompt (as Claude Code does).
  if text:sub(1, 1) == "!" then
    local cmd = vim.trim(text:sub(2))
    if cmd == "" then return false end
    local ts = os.date("%H:%M")
    list[#list + 1] = { kind = "user", id = next_uid("acp:bang:"), ts = ts, text = "!" .. cmd }
    local tool = { kind = "tool", id = next_uid("acp:bang_tool:"), ts = ts, name = "Bash",
      hint = cmd, progs = shell_programs(cmd), input = { lang = "bash", body = cmd } }
    list[#list + 1] = tool
    S.redraw({ to_end = true })
    vim.system({ vim.o.shell or "sh", "-c", cmd }, { cwd = S.cwd or vim.fn.getcwd(), text = true },
      vim.schedule_wrap(function(res)
        local out, err = res.stdout or "", res.stderr or ""
        local combined = out
        if err ~= "" then combined = combined ~= "" and (combined .. "\n" .. err) or err end
        combined = combined:gsub("%s+$", "")
        if combined == "" then combined = ("(exited with code %d)"):format(res.code or 0) end
        tool.output = { lang = "", body = combined, error = (res.code or 0) ~= 0 }
        acp.shell_notes = acp.shell_notes or {}
        acp.shell_notes[#acp.shell_notes + 1] = { cmd = cmd, stdout = out, stderr = err, code = res.code or 0 }
        S.redraw() -- (to the end only if you were following)
      end))
    return true
  end

  -- The agent is working and cannot take a message mid-turn (no steering):
  -- it waits as queued, below the turn, and goes as the next prompt once the
  -- turn ends (built then: !command output since, @files as they are then).
  -- Never a second prompt while one runs.
  if (acp.inflight or 0) > 0 and not acp.steering then
    list[#list + 1] = { kind = "pending", id = next_uid("acp:held:"), ts = os.date("%H:%M"), text = display_text,
      images = #pics > 0 and pics or nil, held = { segs = segs, images = images } }
    S.redraw({ to_end = true })
    return true
  end

  local prompt, text_parts = {}, {}
  if acp.shell_notes and #acp.shell_notes > 0 then
    local notes = {}
    for _, n in ipairs(acp.shell_notes) do
      local parts = { "<bash-input>" .. n.cmd .. "</bash-input>" }
      if n.stdout ~= "" then parts[#parts + 1] = "<bash-stdout>" .. n.stdout:gsub("%s+$", "") .. "</bash-stdout>" end
      if n.stderr ~= "" then parts[#parts + 1] = "<bash-stderr>" .. n.stderr:gsub("%s+$", "") .. "</bash-stderr>" end
      notes[#notes + 1] = table.concat(parts, "\n")
    end
    acp.shell_notes = {}
    prompt[#prompt + 1] = { type = "text", text = table.concat(notes, "\n") }
  end
  for _, seg in ipairs(segs) do
    local s, pos = seg[1], 1
    while true do
      local a, b, n = s:find("%[Image #(%d+)%]", pos)
      if not a then break end
      if a > pos then text_parts[#text_parts + 1] = s:sub(pos, a - 1) end
      local img_path = images[tonumber(n)]
      if img_path and vim.uv.fs_stat(img_path) then
        if #text_parts > 0 then
          prompt[#prompt + 1] = { type = "text", text = table.concat(text_parts) }
          text_parts = {}
        end
        local f = io.open(img_path, "rb")
        if f then
          local raw = f:read("*a")
          f:close()
          prompt[#prompt + 1] = { type = "image", mimeType = "image/png", data = vim.base64.encode(raw) }
        end
      end
      pos = b + 1
    end
    if pos <= #s then text_parts[#text_parts + 1] = s:sub(pos) end
  end
  if #text_parts > 0 then
    prompt[#prompt + 1] = { type = "text", text = table.concat(text_parts) }
  end
  attach_file_mentions(prompt, text, S.cwd or vim.fn.getcwd())
  if #prompt == 0 then return false end
  -- what you pasted rather than typed, each paste as it stands in the text:
  -- Claude marks them as pasted (Hellion's "pastes" extension of its adapter)
  local pastes = {}
  for _, seg in ipairs(segs) do
    if seg[2] then
      local t = vim.trim((seg[1]:gsub("%[Image #%d+%]", "")))
      if t ~= "" then pastes[#pastes + 1] = t end
    end
  end
  local meta = #pastes > 0 and acp_ext_meta(S, "pastes", { pastes = pastes }) or nil

  -- Claude is working: the message joins the running turn, as in Claude Code
  -- (queued until the agent takes it in); agents without steering queue it
  -- as a prompt of its own
  if (acp.inflight or 0) > 0 and acp.steering then
    local item = { kind = "pending", id = next_uid("acp:queued:"), ts = os.date("%H:%M"), text = display_text,
      images = #pics > 0 and pics or nil }
    list[#list + 1] = item
    S.redraw({ to_end = true })
    acp.request("_session/steering", { sessionId = acp.session_id, prompt = prompt, _meta = meta }, function(err, res)
      if err then
        acp.land(item)
        return vim.notify("Could not add it to the running turn: " .. tostring(err.message), vim.log.levels.WARN)
      end
      -- With Hellion's "steered" extension the agent says when Claude takes it
      -- in (_hellion/steer_taken): until then it waits, queued, at the end.
      -- Without it, accepted is all that is known: it lands now.
      local sid = res and res._meta and res._meta.hellion and res._meta.hellion.steerId
      if sid and acp.ext.steered then item.steer_id = sid else acp.land(item) end
    end)
    return true
  end

  local uid = next_uid("acp:user:")
  -- code checkpoint: the turn's number among your messages, the same after a reload
  local n = 1
  for _, it in ipairs(list) do if it.kind == "user" then n = n + 1 end end
  local sid = acp.session_id
  acp.turn_n = n
  if S.checkpoints then S.checkpoints.start(sid, n) end
  if S.shell_edits then S.shell_edits.refresh() end -- (what changed until now is nobody's)
  local user_item = { kind = "user", id = uid, ts = os.date("%H:%M"), text = display_text, images = #pics > 0 and pics or nil }
  list[#list + 1] = user_item
  if acp.titles and not acp.titles.first and acp.retitle then
    local first = vim.trim((display_text or ""):gsub("%s+", " "))
    if first ~= "" then
      acp.titles.first = vim.fn.strcharpart(first, 0, 50)
      acp.retitle()
    end
  end
  acp.reset_turn()
  acp.inflight = (acp.inflight or 0) + 1
  if acp.tok_reset then acp.tok_reset() end
  S.hook = { state = "working", since = os.time(), activity = "thinking", updated = os.time() }
  report_state(S.acp_label, "working", acp.session_id)
  S.redraw({ to_end = true })

  acp.request("session/prompt", {
    sessionId = acp.session_id,
    prompt = prompt,
    _meta = meta,
  }, function(err, res)
    acp.inflight = math.max(0, (acp.inflight or 1) - 1)
    acp.reset_turn() -- (what still streamed is whole now)
    if acp.inflight == 0 and acp.settle_tools then acp.settle_tools() end
    if S.checkpoints then S.checkpoints.finish(sid, n) end
    if S.shell_edits and acp.inflight == 0 then S.shell_edits.settle() end
    local left = {}
    for _, it in ipairs(acp.main) do if it.kind == "pending" and not it.held then left[#left + 1] = it end end
    for _, it in ipairs(left) do acp.land(it) end
    local err_msg = prompt_error(err)
    local stop = not err_msg and type(res) == "table" and res.stopReason or nil
    if stop == "cancelled" then
      user_item.interrupted = true
      if not S.interrupted then S.interrupted = { ended = true } end
    elseif stop and STOP_ERROR[stop] then
      err_msg = STOP_ERROR[stop]
    end
    -- If the agent echoed the exact error text as a synthetic assistant message
    -- (e.g. Claude's usage-limit banner), drop that duplicate so it lives in
    -- the status row instead of reading as normal assistant prose.
    if err and err_msg then
      local last = acp.main[#acp.main]
      if last and last.kind == "text" and not last.summary then
        local t = vim.trim(last.text or ""):gsub("%s*\n%s*", " · ")
        if t == err_msg or (type(err.message) == "string" and t == vim.trim(err.message):gsub("%s*\n%s*", " · ")) then
          table.remove(acp.main)
        end
      end
    end
    if acp.inflight == 0 then
      if not err_msg then
        -- the first message held while it worked goes now, as a turn of its own
        for i, it in ipairs(acp.main) do
          if it.held then
            table.remove(acp.main, i)
            vim.schedule(function() M.send(S, it.held.segs, it.held.images) end)
            break
          end
        end
      else
        -- Don't send held messages into an errored turn; put the first back in
        -- the compose box if it is empty so the user can retry once ready.
        local held = {}
        for i = #acp.main, 1, -1 do
          if acp.main[i].held then table.insert(held, 1, table.remove(acp.main, i)) end
        end
        if #held > 0 and S.compose_buf and api.nvim_buf_is_valid(S.compose_buf) and S.compose_set then
          local cur = vim.trim(table.concat(api.nvim_buf_get_lines(S.compose_buf, 0, -1, false), "\n"))
          if cur == "" then
            local raw = {}
            for _, seg in ipairs(held[1].held.segs or {}) do raw[#raw + 1] = seg[1] end
            S.compose_set(vim.trim(table.concat(raw)), held[1].images)
          end
        end
      end
      S.hook = { state = "idle", activity = "", updated = os.time(),
        last_turn = S.hook.since and (os.time() - S.hook.since) or nil,
        error = err_msg }
      report_state(S.acp_label, "idle", acp.session_id)
      -- agy says nothing of its limits on its own: asked after a turn, at most every 30 s
      if acp.usage_cli and acp.fetch_quota and os.time() - (acp.usage_at or 0) >= 30 then
        acp.usage_at = os.time()
        acp.fetch_quota()
      end
    elseif err_msg then
      vim.notify("ACP prompt error: " .. err_msg, vim.log.levels.ERROR)
    end
    S.redraw()
  end)
  return true
end

-- The tasks list and its views, from what the agent reported (no files to read).
local function tail_line(path)
  if not path then return "" end
  local f = io.open(path, "rb")
  if not f then return "" end
  local size = f:seek("end") or 0
  f:seek("set", math.max(0, size - 4096))
  local tail = f:read("*a") or ""
  f:close()
  local last = ""
  for line in tail:gmatch("[^\r\n]+") do
    local s = vim.trim(line)
    if s ~= "" then last = s end
  end
  return last
end
function M.tasks(S)
  local t = S.acp and S.acp.tasks or { agents = {}, shells = {} }
  for _, sh in ipairs(t.shells) do
    if not sh.done and sh.file then
      local line = tail_line(sh.file)
      if line ~= "" then sh.now = line end
    end
  end
  return t
end
function M.view_items(S, it)
  local acp = S.acp
  if it.kind == "agent" then
    local c = acp.children[it.id] or (it.tool and acp.children["tool:" .. it.tool])
    if c then return c.items end
    -- nothing of its own came: what it was asked, and what it answered
    local out = {}
    if it.item and it.item.input then out[1] = { kind = "user", id = it.id .. ":task", ts = "", text = it.item.input.body } end
    return out
  end
  return {}
end
local function stop_task(S, it, done)
  S.acp.request("_session/async_task/stop", { sessionId = S.acp.session_id, asyncTaskId = it.id }, function(err, res)
    if err or not (res and res.stopped ~= false) then
      vim.notify("Could not stop " .. (it.description ~= "" and it.description or it.id)
        .. (err and (": " .. tostring(err.message)) or ""), vim.log.levels.WARN)
    elseif done then done() end
  end)
end
function M.stop_task(S, it)
  if it.done then return vim.notify("It has ended already") end
  stop_task(S, it, function() vim.notify("Stopped " .. (it.description ~= "" and it.description or "it")) end)
end
-- What this agent does, as far as the protocol and Hellion's extensions of
-- its adapter (adapters/<agent>/, announced at initialize) allow. Nothing is
-- assumed: each feature from what the agent advertised, or from what is known
-- of how the agent works when it advertises nothing (agy: AGENT_WAYS).
--
-- agy (Antigravity's `agy acp`), as of 1.5.30: no jetbrains-air capabilities
-- (no tasks, rewind cursors or subagent sessions), no steering, no quota/status;
-- it does send its questions as elicitation forms.
local AGENT_WAYS = {
  agy = {
    background = { native = "agy moves a command to the background itself once it runs past a few seconds" },
    tasks = { native = "agy runs long commands and subagents in the background itself and tells its model when they end; it does not list them" },
    stop_task = { native = "agy manages its background commands itself and does not list them" },
    stop_agents = { native = "agy manages its subagents itself and does not list them" },
    pastes = { native = "agy takes pasted text as typed text; it has no notion of a paste" },
    compaction = { native = "agy compacts on its own (and on /compact) but does not say when, so no divider is drawn" },
  },
}
local function agent_kind(S)
  local info = S.acp and S.acp.agent_info or {}
  if (info.name or ""):find("Antigravity", 1, true) or S.acp_label == "agy" then return "agy" end
  if (info.name or ""):find("claude%-agent%-acp") then return "claude" end
  return S.acp_label or "acp"
end
M.agent_kind = agent_kind

function M.features(S)
  local acp = S.acp or {}
  local ext, caps, air = acp.ext or {}, acp.capabilities or {}, acp.air or {}
  local ways = AGENT_WAYS[agent_kind(S)] or {}
  local function ext_or(name, why) return ext[name] and true or ways[name] or why end
  local function air_or(cap, id, why) return air[cap] and true or ways[id] or why end
  local modes = acp.modes and acp.modes.availableModes or {}
  local models = acp.models and acp.models.availableModels or {}
  return {
    interrupt = true, dialog = true, sessions = true, send = true, live_text = true, permissions = true,
    commands = true, file_mentions = true, shell_mode = true,
    -- not known until the session is up: supported meanwhile
    model = (not acp.session_id or acp.config and acp.config.model or #models > 0) and true
      or "the agent offers no models to pick from",
    mode = (not acp.session_id or acp.config and acp.config.mode or #modes > 0) and true
      or "the agent has no permission modes",
    rewind = air.sessionRewind and true or { partial =
      "code is put back, but the agent cannot cut its conversation after your first message" },
    background = ext_or("background", "the agent's adapter has no request for it, and no Hellion extension adds one"),
    voice = "an agent's voice input is part of its own terminal UI; Hellion has no dictation of its own yet",
    -- an elicitation form is a plain request: Claude and agy both ask through it
    questions = true,
    tasks = air_or("asyncTasks", "tasks", "the agent does not report its subagents or background shells"),
    stop_task = air_or("asyncTasks", "stop_task", "the agent does not report its background shells"),
    stop_agents = (air.nativeSubagentSessions or air.backgroundSubagents) and true or ways.stop_agents
      or "the agent does not report its subagents",
    compaction = (agent_kind(S) == "claude" or acp.saw_compaction) and true or ways.compaction
      or "the agent does not report its compactions",
    steer = acp.steering and true or { partial =
      "the agent cannot take a message mid-turn: it waits as queued and goes once the turn ends" },
    pastes = ext_or("pastes", "the agent's adapter has no way to mark pasted text, and no Hellion extension adds one"),
    usage = (caps.quota or acp.quota or acp.usage_cli) and true or "the agent reports no usage",
    history = caps.loadSession and true or "the agent cannot load an earlier session",
    resume = caps.loadSession and true or "the agent cannot load an earlier session, so a reload starts a new one",
  }
end

function M.stop_agents(S)
  local n = 0
  for _, a in ipairs(S.acp.tasks.agents) do
    if not a.done then n = n + 1; stop_task(S, a) end
  end
  vim.notify(n > 0 and ("Stopping %d subagent%s"):format(n, n == 1 and "" or "s") or "No subagent is running")
end

function M.refresh(S)
  if not S.acp then return end
  if S.acp.real_times then S.acp.real_times() end
  if S.acp.fetch_quota then S.acp.fetch_quota() end
  if S.invalidate then S.invalidate(true) end
end

function M.attach(S)
  local acp_cmd = S.acp_cmd or { "agy", "acp" }
  local cwd = S.cwd or vim.fn.getcwd()
  S.acp_label = S.acp_label or (acp_cmd[1] or "acp")
  S.checkpoints = checkpoints.new(cwd)
  S.shell_edits = shell_edits.new(cwd)
  S.acp_commands = {}

  local next_id = 0
  local pending = {}
  local stream_buf = ""
  local tools_by_id = {}
  local current_text = nil
  local current_thought = nil

  local acp = { session_id = nil, capabilities = nil }
  S.acp = acp

  function acp.reset_turn()
    current_text, current_thought = nil, nil
  end

  local function send_msg(tbl)
    if not acp.job then return end
    vim.fn.chansend(acp.job, vim.json.encode(tbl) .. "\n")
  end

  function acp.request(method, params, cb)
    next_id = next_id + 1
    local id = next_id
    pending[id] = cb
    send_msg({ jsonrpc = "2.0", id = id, method = method, params = params or vim.empty_dict() })
  end

  function acp.notify(method, params)
    send_msg({ jsonrpc = "2.0", method = method, params = params or vim.empty_dict() })
  end

  -- the cursor to the first option of what waits, if you were reading along;
  -- after the batched redraws, which would take it back to the end
  local function focus_ask(item)
    if not S.following then return end
    vim.defer_fn(function()
      S.redraw()
      for l = 1, api.nvim_buf_line_count(S.buf) do
        local m = S.marks[l]
        if m and m.row and m.row.ask and m.row.ask.item == item then
          S.following = false
          api.nvim_win_set_cursor(S.win, { l, 0 })
          break
        end
      end
    end, 60)
  end

  -- What the agent waits on you for: a permission or a question, drawn in the
  -- transcript as Claude's questions always were; <CR> on an option picks it,
  -- "other…" takes your own text from the compose box, "▶ send" answers
  -- several at once. asks[item.id] = { msg_id, kind = "perm" | "elicit", ... }
  local asks = {}
  acp.asks = asks
  local function answered(item, body)
    asks[item.id] = nil
    if body == "cancelled" then
      for _, q in ipairs(item.ask.questions or {}) do q.answer = q.answer or "cancelled" end
    end
    item.output = { lang = "", body = body or "", error = false }
    S.ASK.picks[item.id], S.ASK.sending = nil, nil
    S.ASK.epoch = S.ASK.epoch + 1
    if S.hook.state == "waiting" and not next(asks) then
      S.hook.state, S.hook.activity = "working", "thinking"
      report_state(S.acp_label, "working", acp.session_id)
    end
    S.redraw({ stay = true })
  end
  -- your picks, as the agent wants them
  local function finish(item)
    local a = asks[item.id]
    if not a then return vim.notify("That question is no longer waiting") end
    local picks = S.ASK.picks[item.id] or {}
    local qs = item.ask.questions
    if a.kind == "perm" then
      local i = next((picks[1] or {}).set or {})
      local choice = i and a.options[i]
      if not choice then return end
      qs[1].answer = choice.name or choice.optionId
      send_msg({ jsonrpc = "2.0", id = a.msg_id, result = { outcome = { outcome = "selected", optionId = choice.optionId } } })
      return answered(item, qs[1].answer)
    end
    local content = {}
    for qi, q in ipairs(qs) do
      local f, p = a.fields[qi], picks[qi] or { set = {} }
      if f then
        local vals, labels = {}, {}
        for i = 1, #(q.options or {}) do
          if p.set[i] then
            vals[#vals + 1] = f.values[i] or q.options[i].label
            labels[#labels + 1] = q.options[i].label
          end
        end
        if p.other and p.other ~= "" then
          labels[#labels + 1] = p.other
          if f.custom then content[f.custom] = p.other end
        end
        if f.multi then content[f.key] = vals
        elseif vals[1] then content[f.key] = vals[1]
        elseif p.other and not f.custom then content[f.key] = p.other end
        q.answer = table.concat(labels, ", ")
      end
    end
    send_msg({ jsonrpc = "2.0", id = a.msg_id, result = { action = "accept", content = content } })
    answered(item)
  end
  -- interrupting: whatever waits is answered "cancelled"
  function acp.cancel_asks()
    for id, a in pairs(asks) do
      send_msg({ jsonrpc = "2.0", id = a.msg_id, result = a.kind == "perm"
        and { outcome = { outcome = "cancelled" } } or { action = "cancel" } })
      if a.item then answered(a.item, "cancelled") end
      asks[id] = nil
    end
  end
  S.ASK.click = function(at)
    local item = at.item
    if not asks[item.id] then return vim.notify("That question is no longer waiting") end
    local qs = item.ask.questions
    if at.send then
      if not require("hellion.render").ask_ready(S, item) then return vim.notify("Pick an answer to each question first") end
      return finish(item)
    end
    local q = qs[at.q]
    S.ASK.picks[item.id] = S.ASK.picks[item.id] or {}
    local picks = S.ASK.picks[item.id]
    picks[at.q] = picks[at.q] or { set = {} }
    local pick = picks[at.q]
    local function changed()
      S.ASK.epoch = S.ASK.epoch + 1
      S.redraw({ stay = true })
      if #qs == 1 and not q.multi and require("hellion.render").ask_ready(S, item) then finish(item) end
    end
    if at.i == #(q.options or {}) + 1 then -- other…: typed in the compose box
      S.ASK.typing = { item = item, q = at.q, back = api.nvim_win_get_cursor(S.win)[1] }
      S.ASK.take = function(text)
        S.ASK.typing = nil
        if not asks[item.id] then return vim.notify("That question is no longer waiting; your text stays in the box") end
        api.nvim_buf_set_lines(S.compose_buf, 0, -1, false, {})
        if api.nvim_win_get_height(S.compose_win) ~= 1 then api.nvim_win_set_height(S.compose_win, 1) end
        vim.cmd("stopinsert")
        api.nvim_set_current_win(S.win)
        pick.other = text ~= "" and text or nil
        if not q.multi and text ~= "" then pick.set = {} end
        changed()
      end
      api.nvim_buf_set_lines(S.compose_buf, 0, -1, false, pick.other and vim.split(pick.other, "\n") or { "" })
      api.nvim_set_current_win(S.compose_win)
      vim.cmd("startinsert!")
      return
    end
    if q.multi then pick.set[at.i] = not pick.set[at.i] or nil
    else pick.set, pick.other = { [at.i] = true }, nil end
    changed()
  end

  -- A tool call as the transcript draws it: the tool's own name, a hint from
  -- its input, the input shown the same way (a command, an edit as -/+ lines,
  -- a file's content, else JSON), and its output. Claude's adapter names the
  -- tool in _meta.claudeCode.toolName (its title is for display: "Terminal",
  -- the command); other agents only give a title and a kind.
  local KIND_NAMES = { execute = "Bash", read = "Read", edit = "Edit", delete = "Delete", move = "Move",
    search = "Grep", fetch = "WebFetch", think = "Think" }
  local function json_pretty(v)
    local ok, out = pcall(vim.json.encode, v, { indent = "  " })
    return ok and out or vim.json.encode(v)
  end
  local function unfence(body) -- the adapter wraps output in a ```console fence
    local inner = body:match("^```[%w_-]*\n(.*)\n```%s*$")
    return inner or body
  end
  -- Code checkpoints: what an edit tool changed, recorded for rewind only from
  -- exact information, the file before the tool ran. Two sources, the same for
  -- any agent: _meta.hellion.files on a tool call update (an adapter
  -- extension's report of each file's old contents: Claude's), or a diff whose
  -- new text is the whole file now on disk (agy's: whole files, not snippets).
  -- A new file (no old text) counts as made by the tool only if Hellion saw it
  -- missing when the call was announced. Anything else an edit tool touched is
  -- recorded as not exact, and a rewind names it rather than guess.
  local EDIT_TOOLS = { Edit = true, Write = true, MultiEdit = true, NotebookEdit = true }
  local function record_change(item, u, inp)
    local cp, sid, n = S.checkpoints, acp.session_id, acp.turn_n
    if not (cp and sid and n) then return end
    local tool = u.toolCallId
    local function path_of() return inp and (inp.file_path or inp.Path or inp.notebook_path)
      or (u.locations and u.locations[1] and u.locations[1].path) end
    local is_edit = u.kind == "edit" or EDIT_TOOLS[item.name or ""]
    -- the file's presence when the call is announced, before it runs
    if is_edit and u.status ~= "completed" and u.status ~= "failed" then
      local abs = cp.abs(path_of())
      if abs then
        item._cp_seen = item._cp_seen or {}
        if item._cp_seen[abs] == nil then
          local st = vim.uv.fs_stat(abs)
          item._cp_seen[abs] = st ~= nil and st.type == "file"
        end
      end
    end
    local files = u._meta and u._meta.hellion and u._meta.hellion.files
    if type(files) == "table" then
      item._cp_meta = true
      for _, f in ipairs(files) do
        if type(f) == "table" and f.path then
          if f.type == "create" then
            cp.record(sid, n, { path = f.path, tool = tool, existed = false })
          elseif type(f.originalFile) == "string" then
            cp.record(sid, n, { path = f.path, tool = tool, existed = true, old_text = f.originalFile })
          else
            cp.record(sid, n, { path = f.path, tool = tool, skip = "its old contents were not reported" })
          end
        end
      end
      return
    end
    if item._cp_meta or u.status ~= "completed" then return end
    local seen = {}
    for _, c in ipairs(u.content or {}) do
      local abs = type(c) == "table" and c.type == "diff" and cp.abs(c.path)
      if abs then
        seen[abs] = true
        local now = checkpoints.read(abs)
        local e = { path = abs, tool = tool }
        if now == nil or now ~= c.newText then
          e.skip = "its old contents were not reported"
        elseif type(c.oldText) == "string" then
          e.existed, e.old_text = true, c.oldText
        elseif item._cp_seen and item._cp_seen[abs] == false then
          e.existed = false
        else
          e.skip = "not known whether it existed before"
        end
        cp.record(sid, n, e)
      end
    end
    local abs = is_edit and cp.abs(path_of())
    if abs and not seen[abs] then
      cp.record(sid, n, { path = abs, tool = tool, skip = "its old contents were not reported" })
    end
  end

  -- A shell call that changed files is an edit done another way: Hellion
  -- compares the disk before and after it (shell_edits.lua), and draws it as
  -- "Edit via Bash" with the diff, counted with the edits. Rewind gets the old
  -- files too. Only for calls seen live: replayed history has no before.
  local READ_ONLY = { Read = true, Grep = true, Glob = true, LS = true, WebFetch = true, WebSearch = true,
    Think = true, TodoWrite = true, AskUserQuestion = true, ExitPlanMode = true, BashOutput = true }
  local function cmd_text(c)
    if type(c) == "table" then return table.concat(vim.tbl_map(tostring, c), " ") end
    return c and tostring(c) or nil
  end
  local function shell_change(item, u, inp)
    local W = S.shell_edits
    if not (W and acp.turn_n) then return end
    local done = u.status == "completed" or u.status == "failed"
    if (item.name == "Bash" or item.via) and not item._sh and not done and not item.output then
      item._sh = W.begin()
    end
    if item._sh and inp then W.command(item._sh, cmd_text(inp.command or inp.CommandLine)) end
    if not done or item._sh_done then return end
    item._sh_done = true
    if not item._sh then
      if not READ_ONLY[item.name or ""] and u.kind ~= "read" and u.kind ~= "search" and u.kind ~= "fetch"
        and u.kind ~= "think" then
        W.refresh() -- (what it changed is its own, not a shell call's)
      end
      return
    end
    local changes, unshown, overlap = W.finish(item._sh)
    local cp, sid, n = S.checkpoints, acp.session_id, acp.turn_n
    for _, c in ipairs(changes) do
      if cp and sid then
        cp.record(sid, n, { path = c.path, tool = u.toolCallId, existed = c.old ~= nil, old_text = c.old })
      end
    end
    for _, f in ipairs(unshown) do
      if cp and sid then cp.record(sid, n, { path = f.path, tool = u.toolCallId, skip = f.why }) end
    end
    if #changes == 0 then return end
    local diffs, add_n, rm_n, names = {}, 0, 0, {}
    for _, c in ipairs(changes) do
      local d, a, r = unified_diff(c.path, c.old or "", c.new or "")
      if d then
        diffs[#diffs + 1] = d[1]
        add_n, rm_n = add_n + a, rm_n + r
        names[#names + 1] = vim.fs.basename(c.path)
      end
    end
    if #diffs == 0 then return end
    item.diff, item.add, item.rm = diffs, add_n, rm_n
    item.via, item.via_overlap = "Bash", overlap or nil
    item.via_hint = table.concat(names, ", ") .. ((item.hint or "") ~= "" and (" · " .. item.hint) or "")
    item.name, item.hint = "Edit", item.via_hint
  end

  local function apply_tool_fields(item, u)
    local meta = u._meta and u._meta.claudeCode
    local named = (meta and meta.toolName) or u.name
    if named then item.name, item.named = named, true
    elseif not item.named and (u.title or u.kind) then
      item.name = TOOL_NAMES[(u.title or ""):lower()] or KIND_NAMES[u.kind] or u.title or "Tool"
    end
    if u.title and not item.named and item.name ~= u.title then item.title = u.title end
    if u.title and item.named and u.title ~= item.name then item.title = u.title end
    local inp = type(u.rawInput) == "table" and u.rawInput or nil
    if inp then
      item.raw = inp
      local hint = inp.description or inp.file_path or inp.query or inp.pattern or inp.skill
        or inp.command or inp.prompt or inp.toolSummary or inp.Path or inp.CommandLine or ""
      item.hint = tostring(hint):gsub("%s+", " ")
      local path = inp.file_path or inp.Path or ""
      local lang = path ~= "" and (vim.filetype.match({ filename = path }) or "") or ""
      local cmd = inp.command or inp.CommandLine
      if item.name == "Bash" and cmd or (cmd and not item.named) then
        item.input = { lang = "bash", body = tostring(cmd) }
        item.progs = shell_programs(tostring(cmd))
      elseif item.name == "Edit" and inp.old_string then
        local d = {}
        for _, l in ipairs(vim.split(inp.old_string, "\n", { plain = true })) do d[#d + 1] = "-" .. l end
        for _, l in ipairs(vim.split(inp.new_string or "", "\n", { plain = true })) do d[#d + 1] = "+" .. l end
        item.input = { lang = "diff", body = table.concat(d, "\n") }
      elseif item.name == "Write" and (inp.content or inp.Content) then
        item.input = { lang = lang, body = tostring(inp.content or inp.Content) }
      elseif item.name ~= "Read" then
        local rest = {}
        for k, v in pairs(inp) do if k ~= "description" then rest[k] = v end end
        if next(rest) then item.input = { lang = "json", body = json_pretty(rest) } end
      end
      item.read_lang = item.name == "Read" and lang or ""
      if item.name == "AskUserQuestion" and type(inp.questions) == "table" then
        local qs = {}
        for _, q in ipairs(inp.questions) do
          local opts = {}
          for _, o in ipairs(q.options or {}) do opts[#opts + 1] = { label = o.label or "", description = o.description or "" } end
          qs[#qs + 1] = { header = q.header or "", question = q.question or "", multi = q.multiSelect and true or false, options = opts }
        end
        item.ask = item.ask or { questions = qs }
      end
    end
    if (item.hint or "") == "" and item.title then item.hint = tostring(item.title):gsub("%s+", " ") end
    local diffs, add_n, rm_n = extract_diffs(u)
    if diffs then
      item.diff, item.add, item.rm = diffs, add_n, rm_n
    end
    if item.via then item.name, item.hint = "Edit", item.via_hint end -- (a later update renames it Bash)
    record_change(item, u, inp)
    shell_change(item, u, inp)
  end

  -- Where updates go: the main conversation, or a subagent's own (its
  -- session, or anything tagged with the Agent call it runs under).
  acp.main = S.items
  local main = { key = "main", tools = tools_by_id }
  function main.list() return acp.main end
  function acp.set_main(list)
    acp.main = list
    if S.view and S.saved then S.saved.items = list else S.items = list end
  end
  acp.children, acp.child_of_tool, acp.compactions = {}, {}, {}
  -- what runs besides the conversation, for the tasks list (the same entries
  -- the session parser gives: id, kind, description, done, start, end, file…)
  acp.tasks, acp.agents_by_id, acp.shells_by_id, acp.auto_turns = { agents = {}, shells = {} }, {}, {}, {}
  S.tasks = acp.tasks
  local function child(key)
    local c = acp.children[key]
    if not c then
      c = { key = key, tools = {}, items = {} }
      function c.list() return c.items end
      acp.children[key] = c
    end
    return c
  end
  local function stream_of(params, u)
    local sid = params.sessionId
    if sid and acp.session_id and sid ~= acp.session_id then return child(acp.child_of_tool[sid] or sid) end
    local ptu = u._meta and u._meta.claudeCode and u._meta.claudeCode.parentToolUseId
    if ptu then return child(acp.child_of_tool[ptu] or ("tool:" .. ptu)) end
    return main
  end
  local function settle(st) -- what was streaming in it is whole now
    if st.text then st.text.live = nil end
    if st.thought then st.thought.live = nil end
    st.text, st.thought = nil, nil
  end
  function acp.reset_turn() settle(main) end
  function acp.settle_tools(all)
    for _, it in ipairs(acp.main) do
      if it.kind == "tool" and not it.output and not asks[it.id]
          and (all or (not it.agent and not it.shell)) then
        it.output = { lang = "", body = "", error = false }
      end
    end
  end
  -- A message sent while the agent worked, now part of the conversation:
  -- out of the queued section at the end, into the history where it lands
  -- (what streamed before it is whole: what comes after starts below it).
  function acp.land(it)
    for i, x in ipairs(acp.main) do
      if x == it then table.remove(acp.main, i); break end
    end
    settle(main)
    it.kind = "queued" -- ("sent while working")
    acp.main[#acp.main + 1] = it
    S.redraw()
  end
  -- another session: nothing of the last one stays
  function acp.fresh_session(sid)
    acp.session_id = sid
    for k in pairs(tools_by_id) do tools_by_id[k] = nil end
    acp.children, acp.child_of_tool, acp.compactions = {}, {}, {}
    for i = #acp.tasks.agents, 1, -1 do acp.tasks.agents[i] = nil end
    for i = #acp.tasks.shells, 1, -1 do acp.tasks.shells[i] = nil end
    acp.agents_by_id, acp.shells_by_id, acp.auto_turns, acp.shell_notes = {}, {}, {}, {}
    settle(main)
    acp.set_main({})
    if S.invalidate then S.invalidate(true) else S.last_rows = {}; S.cache = {} end
  end

  -- Output tokens by the working row: an estimate while text streams (its
  -- characters, about 4 to a token), made exact each time a response ends
  -- (Claude: _hellion/output_tokens). The rate counts the last 3 seconds and
  -- shows only while text comes in; the text is worked out once a second, so
  -- the row does not flicker.
  local CHARS_PER_TOKEN, WINDOW_MS = 4, 3000
  function acp.tok_reset() acp.tok = { msgs = {}, exact = 0, chars = 0, samples = {}, at = -1e9 } end
  acp.tok_reset()
  function acp.tok_text(n)
    local t = acp.tok
    t.chars = t.chars + n
    t.samples[#t.samples + 1] = { t = vim.uv.now(), n = n }
    if (t.text or "") == "" then t.at = -1e9 end -- (the first text shows at once)
  end
  function acp.tok_exact(id, n)
    local t = acp.tok
    t.msgs[id] = n
    t.exact = 0
    for _, v in pairs(t.msgs) do t.exact = t.exact + v end
    t.chars, t.at = 0, -1e9 -- (the estimate so far is that response's: now exact)
  end
  local function short(n)
    if n < 1000 then return tostring(math.floor(n + 0.5)) end
    return ("%.1fk"):format(n / 1000)
  end
  function S.speed_text()
    local t, now = acp.tok, vim.uv.now()
    if now - t.at < 1000 then return t.text end
    t.at = now
    while #t.samples > 0 and now - t.samples[1].t > WINDOW_MS do table.remove(t.samples, 1) end
    local parts = {}
    local s = t.samples
    if #s > 0 and now - s[#s].t < 1500 then
      local chars = 0
      for _, x in ipairs(s) do chars = chars + x.n end
      local secs = math.max(1, (now - s[1].t) / 1000)
      parts[#parts + 1] = ("~%d tok/s"):format(math.floor(chars / CHARS_PER_TOKEN / secs + 0.5))
    end
    local total = t.exact + t.chars / CHARS_PER_TOKEN
    if total >= 1 then
      parts[#parts + 1] = "↓ " .. (next(t.msgs) and "" or "~") .. short(total) .. " tok"
    end
    t.text = table.concat(parts, " · ")
    return t.text
  end

  -- One redraw for all the updates that arrive together: it runs once the
  -- event loop has handled the messages already read.
  local redraw_due = false
  local function soon()
    if redraw_due then return end
    redraw_due = true
    vim.schedule(function() redraw_due = false; S.redraw() end)
  end

  local function handle_update(params)
    local u = params and params.update
    if not u then return end
    local kind = u.sessionUpdate
    local st = stream_of(params, u)
    local list = st.list()
    if kind ~= "user_message_chunk" then
      local last = list[#list]
      if last and last.replaying then last.replaying = nil end
    end

    if (kind == "agent_message_chunk" or kind == "agent_thought_chunk") and u.content and u.content.type == "text" then
      local thought = kind == "agent_thought_chunk"
      local slot = thought and "thought" or "text"
      if thought then
        if st.text then st.text.live = nil; st.text = nil end
      elseif st.thought then st.thought.live = nil; st.thought = nil end
      local streaming = st == main and (acp.inflight or 0) > 0
      local created = false
      if not st[slot] then
        st[slot] = { kind = thought and "thought" or "text", id = next_uid(("acp:%s:%s:"):format(st.key, slot)),
          ts = os.date("%H:%M"), text = "", live = true, mid = u.messageId }
        list[#list + 1] = st[slot]
        created = true
      end
      local it, piece = st[slot], u.content.text or ""
      local buffered = require("hellion.anim").stream.push(S, it, piece, streaming)
      if streaming then acp.tok_text(#piece) end
      -- A turn the agent starts on its own (answering a background subagent or
      -- shell) has no prompt response to end it: its text is whole once the
      -- stream has been quiet a moment. Subagents' own streams likewise.
      if (acp.inflight or 0) == 0 or st ~= main then
        acp.quiet = acp.quiet or {}
        local t = acp.quiet[st.key] or vim.uv.new_timer()
        acp.quiet[st.key] = t
        t:stop()
        t:start(1500, 0, vim.schedule_wrap(function()
          if (acp.inflight or 0) == 0 or st ~= main then settle(st); soon() end
        end))
      end
      if created or not buffered then soon() end

    elseif kind == "user_message_chunk" and u.content and u.content.type == "text" then
      -- Replay during session/load: one message may come in several chunks
      settle(st)
      local last = list[#list]
      if last and last.kind == "user" and last.replaying then
        last.text = last.text .. (u.content.text or "")
        return soon()
      end
      list[#list + 1] = { replaying = true, kind = "user", id = next_uid("acp:user:" .. st.key .. ":"),
        ts = os.date("%H:%M"), text = u.content.text or "", uuid = u.messageId }
      soon()

    elseif kind == "tool_call" or kind == "tool_call_update" then
      local item
      if kind == "tool_call" then
        settle(st)
        local tid = u.toolCallId or ("tool:" .. tostring(#list + 1))
        item = st.tools[tid]
        if not item then
          item = { kind = "tool", id = tid, ts = os.date("%H:%M"), name = "Tool", hint = "" }
          st.tools[tid] = item
          list[#list + 1] = item
          if st == main and (acp.inflight or 0) > 0 then
            require("hellion.anim").enter.enqueue(S, item)
          end
        end
      else
        item = st.tools[u.toolCallId]
      end
      if item then
        apply_tool_fields(item, u)
        if kind == "tool_call" and st ~= main and acp.agents_by_id[st.key] then
          acp.agents_by_id[st.key].tools = (acp.agents_by_id[st.key].tools or 0) + 1
        end
        local finished = u.status == "completed" or u.status == "failed"
        if finished then
          local parts = {}
          for _, c in ipairs(u.content or {}) do
            if type(c) == "table" and c.type == "content" and c.content and c.content.type == "text" then
              parts[#parts + 1] = c.content.text
            end
          end
          local body = table.concat(parts, "\n")
          if body == "" then
            if type(u.rawOutput) == "string" then body = u.rawOutput
            elseif type(u.rawOutput) == "table" then body = vim.json.encode(u.rawOutput) end
          end
          item.output = { lang = item.read_lang or "", body = unfence(body), error = u.status == "failed" }
          if item.ask and not asks[item.id] then
            -- a question answered before (a loaded session): the answers from
            -- Claude's result, 'The user answered: "Q"="A" notes: … "Q2"="B"'
            for _, q in ipairs(item.ask.questions or {}) do
              local esc = vim.pesc(q.question)
              q.answer = q.answer or body:match('"' .. esc .. '"="(.-)"')
              q.note = q.note or body:match('"' .. esc .. '"="[^"]*" notes: (.-)%.%s')
            end
          end
          if st == main then S.hook.activity = "thinking" end
        elseif kind == "tool_call" and st == main then
          S.hook.activity = item.name .. (item.hint ~= "" and (" · " .. item.hint) or "")
        end
        soon()
      end

    elseif kind == "subagent_spawned" then
      -- a subagent: an Agent call in the transcript, an entry in the tasks list
      local id = u.subagentSessionId
      if not id then return end
      local tool = id:match(":replay%-subagent:(.+)$")
      if tool then acp.child_of_tool[tool] = id end
      local a = acp.agents_by_id[id]
      if not a then
        a = { id = id, kind = "agent", description = u.name or u.task or "", type = u.agentType or "",
          model = u.model or "", done = false, start = os.time(), tools = 0, tool = tool }
        acp.agents_by_id[id] = a
        table.insert(acp.tasks.agents, 1, a)
        local item = (tool and tools_by_id[tool]) or {
          kind = "tool", id = "acp:agent:" .. id, ts = os.date("%H:%M"), name = "Agent", hint = a.description,
          input = (u.prompt or u.task) and { lang = "markdown", body = u.prompt or u.task } or nil }
        item.name, item.agent = "Agent", id
        if not tools_by_id[item.id] then
          tools_by_id[item.id] = item
          acp.main[#acp.main + 1] = item
        end
        a.item = item
      end
      soon()

    elseif kind == "subagent_state_update" then
      local a = acp.agents_by_id[u.subagentSessionId]
      if a and u.state and u.state ~= "running" and u.state ~= "idle" then
        a.done, a["end"], a.state = true, os.time(), u.state
        if a.item and not a.item.output then
          a.item.output = { lang = "", body = "", error = u.state == "failed" }
        end
      end
      soon()

    elseif kind == "async_task_spawned" then
      -- work going on in the background: a shell, or an autonomous turn
      local id = u.asyncTaskId
      if not id then return end
      if u.taskType == "turn" or u.showInTranscript == false then
        acp.auto_turns[id] = true
        if (acp.inflight or 0) == 0 then
          S.hook = { state = "working", since = S.hook.since or os.time(),
            activity = (u.description and u.description ~= "") and u.description or "working", updated = os.time() }
          report_state(S.acp_label, "working", acp.session_id)
        end
        soon()
        return
      end
      if acp.shells_by_id[id] or acp.agents_by_id[id] then return end
      local item = u.toolCallId and tools_by_id[u.toolCallId]
      local sh = { id = id, kind = "shell", description = u.description or u.name or "", done = false, now = "",
        command = item and item.raw and item.raw.command or u.name or "", file = u.outputFilePath,
        start = os.time(), tool = u.toolCallId, can_stop = u.canStop }
      acp.shells_by_id[id] = sh
      table.insert(acp.tasks.shells, 1, sh)
      if item then item.shell = id end
      soon()

    elseif kind == "async_task_progress" then
      local id = u.asyncTaskId
      if not id then return end
      if acp.auto_turns[id] then
        if u.description and u.description ~= "" and (acp.inflight or 0) == 0 then
          S.hook.activity = u.description
          S.hook.updated = os.time()
        end
        return
      end
      local sh = acp.shells_by_id[id]
      if sh then
        sh.file = u.outputFilePath or sh.file
        if u.description and u.description ~= "" then sh.description = u.description end
        if u.summary and u.summary ~= "" then sh.now = u.summary
        elseif u.lastToolName and u.lastToolName ~= "" then sh.now = u.lastToolName end
        return
      end
      local a = acp.agents_by_id[id]
      if a then
        if u.lastToolName and u.lastToolName ~= "" then a.now = u.lastToolName end
        if u.usage then
          if u.usage.toolUses then a.tools = u.usage.toolUses end
          if u.usage.totalTokens then a.tokens = u.usage.totalTokens end
        end
      end

    elseif kind == "async_task_state_update" then
      local id = u.asyncTaskId
      if acp.auto_turns[id] then
        if u.state and u.state ~= "running" then
          acp.auto_turns[id] = nil
          settle(main)
          if (acp.inflight or 0) == 0 and not next(acp.auto_turns) then
            S.hook = { state = "idle", activity = "", updated = os.time(),
              last_turn = S.hook.since and (os.time() - S.hook.since) or nil }
            report_state(S.acp_label, "idle", acp.session_id)
          end
          soon()
        end
        return
      end
      local sh = acp.shells_by_id[id]
      if not sh then return end
      sh.file = u.outputFilePath or sh.file
      if u.state and u.state ~= "running" and not sh.done then
        sh.done, sh["end"], sh.status, sh.now = true, os.time(), u.state, ""
        sh.exit = (u.summary or ""):match("exit code %d+") or (u.state ~= "completed" and u.state or "")
        -- the notice in the transcript that it ended, as Claude's own
        acp.main[#acp.main + 1] = { kind = "task", id = "acp:task:" .. sh.id, ts = os.date("%H:%M"),
          status = u.state == "completed" and "completed" or u.state, shell = sh.id, inline = (acp.inflight or 0) > 0,
          summary = u.summary or ('Background command "%s" %s'):format(sh.description, u.state) }
      end
      soon()

    elseif kind == "compaction_update" and st == main then
      acp.saw_compaction = true
      -- the ── Compacted rule, with what it went from and to; za shows the summary
      local c = acp.compactions[u.compactionId]
      if not c then
        settle(main)
        c = { kind = "compact", id = "acp:compact:" .. tostring(u.compactionId), ts = os.date("%H:%M"), summary = "", trigger = "manual" }
        acp.compactions[u.compactionId] = c
        acp.main[#acp.main + 1] = c
      end
      local m = u._meta and u._meta.jetbrains and u._meta.jetbrains.air and u._meta.jetbrains.air.contextCompaction or {}
      c.trigger = m.trigger == "automatic" and "auto" or (m.trigger or c.trigger)
      c.pre, c.post, c.ms = m.preTokens or c.pre, m.postTokens or c.post, m.durationMs or c.ms
      if u.status == "in_progress" then S.hook.activity = "compacting" end
      if u.status == "cancelled" or u.status == "failed" then
        for i, it in ipairs(acp.main) do if it == c then table.remove(acp.main, i); break end end
      end
      soon()

    elseif kind == "compaction_summary_chunk" then
      local c = acp.compactions[u.compactionId]
      if c and u.content and u.content.text then c.summary = c.summary .. u.content.text end

    elseif kind == "config_option_update" and st == main and type(u.configOptions) == "table" then
      acp.take_config(u.configOptions)

    elseif kind == "session_info_update" then
      if st == main and u.title ~= nil then
        acp.titles.agent = type(u.title) == "string" and u.title ~= "" and u.title or nil
        acp.retitle()
      end
      local air = u._meta and u._meta.jetbrains and u._meta.jetbrains.air
      if air and air.loadReplayEnd then
        settle(main)
        acp.real_times()
        soon()
      end

    elseif kind == "usage_update" then
      local used, size = u.used or 0, u.size or 0
      if size > 0 and S.set_status then
        S.set_status({ context_window = { used_percentage = math.floor((used / size) * 100 + 0.5) } })
      end

    elseif kind == "cursor_update" then
      -- "before:<message>": a point the conversation can be rewound to, right
      -- before one of your messages. It comes after that message (live: once
      -- the agent took the prompt in; replay: after the message's chunks).
      local id = u.cursorId
      if type(id) == "string" and id:find("^before:") and u.capabilities and u.capabilities.rewind then
        for i = #acp.main, 1, -1 do
          local it = acp.main[i]
          if it.kind == "user" then
            if not it.cursor then it.cursor = id end
            break
          end
        end
      end

    elseif kind == "available_commands_update" and type(u.availableCommands) == "table" then
      local cmds, seen = {}, {}
      for _, c in ipairs(u.availableCommands) do
        local name = (c.name or ""):gsub("^/", "")
        if name ~= "" then
          seen[name] = true
          cmds[#cmds + 1] = {
            name = name,
            desc = c.description or "",
            full = c.description or "",
            hint = c.input and c.input.hint or nil,
          }
        end
      end
      if (acp.usage_cli or acp.capabilities and acp.capabilities.quota) and not seen.usage then
        cmds[#cmds + 1] = { name = "usage", desc = "Show plan usage and limits", full = "Show plan usage and limits" }
      end
      S.acp_commands = cmds
      if S.refresh_commands then S.refresh_commands() end
    end
  end

  local function waiting_on(item, what)
    settle(main)
    S.hook.state, S.hook.activity = "waiting", what
    report_state(S.acp_label, "blocked", acp.session_id, what == "question" and "question" or "permission")
    S.ASK.epoch = S.ASK.epoch + 1
    S.redraw()
    focus_ask(item)
  end

  -- An elicitation form's fields as questions: Claude's AskUserQuestion comes
  -- as question_0, question_0_custom ("other"), question_1… with its options
  -- as oneOf consts; agy's ask_question as q1, q1_other, q2…, the question in
  -- the title; any other form, a question per field.
  local function other_of(props, k)
    for _, suf in ipairs({ "_custom", "_other" }) do
      if props[k .. suf] then return k .. suf end
    end
  end
  local function form_fields(schema)
    local props = (schema or {}).properties or {}
    local keys = vim.tbl_keys(props)
    local function num(k) return tonumber(k:match("^question_(%d+)$") or k:match("^q(%d+)$")) end
    table.sort(keys, function(a, b)
      local na, nb = num(a), num(b)
      if na and nb then return na < nb end
      return a < b
    end)
    local fields = {}
    for _, k in ipairs(keys) do
      local p = props[k]
      local custom_of = p._meta and p._meta._askUserQuestionCustomAnswer and p._meta._askUserQuestionCustomAnswer.questionId
      local is_other = (k:match("^(.*)_custom$") and props[k:match("^(.*)_custom$")])
        or (k:match("^(.*)_other$") and props[k:match("^(.*)_other$")])
      if not custom_of and not is_other then
        local multi = p.type == "array"
        local src = multi and (p.items or {}) or p
        local values, labels = {}, {}
        for _, o in ipairs(src.oneOf or src.anyOf or {}) do
          values[#values + 1] = o.const
          labels[#labels + 1] = { label = o.title or tostring(o.const), description = o.description or "" }
        end
        for _, v in ipairs(src.enum or {}) do values[#values + 1] = v; labels[#labels + 1] = { label = tostring(v), description = "" } end
        fields[#fields + 1] = { key = k, multi = multi, values = values, labels = labels, title = p.title or k,
          about = p.description, custom = other_of(props, k) }
      end
    end
    return fields
  end

  local function handle_request(msg)
    local p = msg.params or {}
    if msg.method == "session/request_permission" then
      local opts = p.options or {}
      local title = (p.toolCall and p.toolCall.title) or "Permission required"
      local ask_opts = {}
      for _, o in ipairs(opts) do
        ask_opts[#ask_opts + 1] = { label = o.name or o.optionId or "Option", description = "" }
      end
      local item = { kind = "tool", id = "acp:perm:" .. tostring(msg.id), ts = os.date("%H:%M"), name = "Approve", hint = title,
        ask = { permission = true, no_other = true, title = title,
          questions = { { header = "", question = "Do you want to proceed?", multi = false, options = ask_opts } } } }
      asks[item.id] = { msg_id = msg.id, kind = "perm", options = opts, item = item }
      acp.main[#acp.main + 1] = item
      waiting_on(item, "approve " .. title)
    elseif msg.method == "elicitation/create" or msg.method == "session/elicitation" then
      local fields = form_fields(p.requestedSchema)
      -- Reuse the companion tool_call in-place (Claude's AskUserQuestion or
      -- agy's ask_question) so no stray tool row splits off from the Ask card.
      local item = p.toolCallId and tools_by_id[p.toolCallId]
      if not item then
        local last = acp.main[#acp.main]
        if last and last.kind == "tool" and not last.output and not last.ask
            and (last.name == "ask_question" or (last.title and last.title:find("ask_question", 1, true))) then
          item = last
        end
      end
      if not (item and item.ask) then
        local qs = {}
        for _, f in ipairs(fields) do
          -- Claude: the title is a short header, the question its description;
          -- agy: the question is the title
          local titled = f.title ~= f.key and f.title or nil
          qs[#qs + 1] = { header = f.about and titled or "", question = f.about or titled or p.message or "",
            multi = f.multi, options = f.labels }
        end
        if item then
          item.name = "AskUserQuestion"
          item.hint = p.message or item.hint or ""
          item.ask = { title = p.message, questions = qs }
          item.output = nil
        else
          item = { kind = "tool", id = "acp:ask:" .. tostring(msg.id), ts = os.date("%H:%M"), name = "AskUserQuestion",
            hint = p.message or "", ask = { title = p.message, questions = qs } }
          acp.main[#acp.main + 1] = item
        end
      end
      asks[item.id] = { msg_id = msg.id, kind = "elicit", fields = fields, item = item }
      waiting_on(item, "question")
    else
      send_msg({ jsonrpc = "2.0", id = msg.id, error = { code = -32601, message = "method not supported" } })
    end
  end

  local function on_line(line)
    if line == "" then return end
    local ok, msg = pcall(vim.json.decode, line, NULL_IS_NIL)
    if not ok or type(msg) ~= "table" then return end
    if msg.id ~= nil and not msg.method then
      local cb = pending[msg.id]
      pending[msg.id] = nil
      if cb then cb(msg.error, msg.result) end
    elseif msg.method and msg.id ~= nil then
      handle_request(msg)
    elseif msg.method == "session/update" then
      handle_update(msg.params)
    elseif msg.method == "quota/status_update" or msg.method == "_quota/status_update" then
      acp.apply_quota(msg.params and msg.params.pools)
    elseif msg.method == "_hellion/output_tokens" then
      -- Claude's exact output tokens for one response (the adapter's
      -- "tokens" extension), sent as the response ends
      local p = msg.params or {}
      if p.sessionId == acp.session_id and p.messageId and tonumber(p.tokens) then acp.tok_exact(p.messageId, p.tokens) end
    elseif msg.method == "_hellion/steer_taken" then
      -- Claude took in a message sent while it worked: it lands in the history here
      local id = msg.params and msg.params.steerId
      for _, it in ipairs(acp.main) do
        if it.kind == "pending" and it.steer_id and it.steer_id == id then acp.land(it); break end
      end
    end
  end

  local function parse_iso_utc(ts)
    if type(ts) ~= "string" then return nil end
    local y, mo, d, h, mi, sec = ts:match("(%d+)-(%d+)-(%d+)T(%d+):(%d+):(%d+)")
    if not y then return nil end
    local t = os.time({ year = y, month = mo, day = d, hour = h, min = mi, sec = sec })
    local utc_off = os.time() - os.time(os.date("!*t"))
    return t + utc_off
  end

  function acp.apply_quota(pools)
    if type(pools) ~= "table" then return end
    acp.quota = pools
    if not S.set_status then return end
    local limits = {}
    for _, pool in ipairs(pools) do
      if pool.poolId == "plan" then
        for _, m in ipairs(pool.meters or {}) do
          if (m.meterId == "five_hour" or m.meterId == "seven_day") and m.usedPercent ~= nil then
            limits[m.meterId] = {
              used_percentage = math.floor(m.usedPercent + 0.5),
              resets_at = parse_iso_utc(m.resetsAt),
            }
          end
        end
      end
    end
    if next(limits) then S.set_status({ rate_limits = limits }) end
  end

  -- The agent's settings. Claude's adapter gives them as config options
  -- (model, effort, mode, fast); plainer agents as models and modes.
  acp.config = {}
  local function option_name(o)
    for _, x in ipairs(o.options or {}) do
      if x.value == o.currentValue then return x.name or x.value end
    end
    return o.currentValue
  end
  local function show_settings()
    if not S.set_status then return end
    local model = acp.config.model and option_name(acp.config.model)
    if not model then
      model = acp.models.currentModelId
      for _, m in ipairs(acp.models.availableModels or {}) do
        if m.modelId == model then model = m.name or model; break end
      end
    end
    local effort = acp.config.effort and acp.config.effort.currentValue
    local fast = acp.config.fast and (acp.config.fast.currentValue == "on" or acp.config.fast.currentValue == "true" or acp.config.fast.currentValue == true)
    S.set_status({ cwd = cwd, model = { display_name = model or S.acp_label },
      effort = { level = effort or (acp.config.mode and acp.config.mode.currentValue) or acp.modes.currentModeId },
      fast_mode = fast or false })
    -- agy's limits are per group of models: the plan follows the model
    if acp.agy_groups and acp.agy_pools then acp.apply_quota(acp.agy_pools(acp.agy_groups)) end
  end
  function acp.take_config(list)
    for _, o in ipairs(list or {}) do if o.id then acp.config[o.id] = o end end
    -- agy's effort is its "thought_level" (set under its own id: set_config)
    if not (acp.config.effort and acp.config.effort.id == "effort") and acp.config.thought_level then
      acp.config.effort = acp.config.thought_level
    end
    show_settings()
  end

  -- agy has no quota/status; `agy usage --json` gives the same figures: per
  -- group of models, a 5-hour and a weekly limit, as the fraction left. The
  -- group of the model in use is the plan (the status line's bars); the
  -- others are listed under /usage by name.
  local function model_name()
    local name = acp.config.model and option_name(acp.config.model)
    if name then return name end
    local id = acp.models and acp.models.currentModelId
    for _, m in ipairs(acp.models and acp.models.availableModels or {}) do
      if m.modelId == id then return m.name or id end
    end
    return id
  end
  local METER = { ["5h"] = { "five_hour", "5-hour limit" }, weekly = { "seven_day", "Weekly limit" } }
  function acp.agy_pools(groups)
    local model, pools, plan = model_name(), {}, nil
    for _, g in ipairs(groups or {}) do
      local meters = {}
      for _, b in ipairs(g.buckets or {}) do
        local m = METER[b.window] or { b.id or b.window, b.name or b.window }
        meters[#meters + 1] = { meterId = m[1], label = m[2], resetsAt = b.reset_time,
          usedPercent = b.remaining_fraction and (1 - b.remaining_fraction) * 100 or nil }
      end
      local pool = { poolId = g.name, label = g.name, meters = meters }
      -- "Models within this group: Gemini 4 Neon, …"; the model in use may
      -- carry more ("Gemini 4 Neon (High)")
      for n in ((g.description or ""):match(":%s*(.*)$") or ""):gmatch("[^,]+") do
        n = vim.trim(n)
        if not plan and model and n ~= "" and model:sub(1, #n) == n then plan = pool end
      end
      pools[#pools + 1] = pool
    end
    plan = plan or pools[1]
    if plan then plan.poolId = "plan" end
    return pools
  end
  local function fetch_usage_cli(done)
    vim.system({ "agy", "usage", "--json" }, { text = true }, vim.schedule_wrap(function(res)
      local ok, out = pcall(vim.json.decode, res.stdout or "", NULL_IS_NIL)
      local groups = ok and type(out) == "table" and out.command and out.command.data and out.command.data.groups
      if res.code == 0 and groups then
        acp.agy_groups = groups
        acp.apply_quota(acp.agy_pools(groups))
        if done then done() end
      elseif done then
        done({ message = "agy usage failed" .. ((res.stderr or "") ~= "" and (": " .. vim.trim(res.stderr)) or "") })
      end
    end))
  end
  local function fetch_quota(done)
    if acp.usage_cli then return fetch_usage_cli(done) end
    if not (acp.capabilities and acp.capabilities.quota) then
      if done then done() end
      return
    end
    acp.request("quota/status", vim.empty_dict(), function(err, res)
      if not err and res and res.pools then acp.apply_quota(res.pools) end
      if done then done(err) end
    end)
  end


  -- The session's name (the terminal title), for every provider: your alias for the
  -- session, else the title the agent gives it, else the one kept in the
  -- session list, else your first message.
  acp.titles = {}
  local function retitle()
    local t = acp.titles
    require("hellion.title").set(t.alias or t.agent or t.index or t.first or "new session")
  end
  acp.retitle = retitle
  function acp.lookup_title()
    local sid = acp.session_id
    if not sid then return retitle() end
    local root = S.root or vim.env.HELLION_ROOT
    if not root then return retitle() end
    vim.system({ "python3", root .. "/sessions.py", "title", S.acp_label or "claude", sid }, { text = true },
      vim.schedule_wrap(function(res)
        if acp.session_id ~= sid then return end
        local ok, d = pcall(vim.json.decode, res.stdout or "")
        if res.code == 0 and ok and type(d) == "table" then
          acp.titles.alias = d.alias ~= "" and d.alias or nil
          acp.titles.index = d.title ~= "" and d.title or nil
        end
        retitle()
      end))
  end

  -- Per-provider defaults ($XDG_STATE_HOME/hellion/defaults.json) so agents
  -- that don't persist ACP config changes (like agy's thought_level) start on
  -- your last chosen model/effort/mode in new sessions.
  local function defaults_path()
    local base = vim.env.XDG_STATE_HOME or ((vim.env.HOME or "") .. "/.local/state")
    return base .. "/hellion/defaults.json"
  end
  local function provider_key()
    return S.acp_label or agent_kind(S) or "default"
  end
  local function read_defaults()
    local p = defaults_path()
    if not vim.uv.fs_stat(p) then return {} end
    local ok, data = pcall(vim.json.decode, table.concat(vim.fn.readfile(p), "\n"), NULL_IS_NIL)
    return (ok and type(data) == "table") and data or {}
  end
  local function save_default(kind, key, val)
    if val == nil then return end
    local p = defaults_path()
    vim.fn.mkdir(vim.fn.fnamemodify(p, ":h"), "p")
    local all = read_defaults()
    local pk = provider_key()
    local cur = type(all[pk]) == "table" and all[pk] or {}
    if kind == "config" then
      cur.config = type(cur.config) == "table" and cur.config or {}
      cur.config[key] = val
    else
      cur[kind] = val
    end
    all[pk] = cur
    pcall(function() vim.fn.writefile({ vim.json.encode(all) }, p) end)
  end
  local function has_opt(o, val)
    if not o or type(o.options) ~= "table" or #o.options == 0 then return true end
    for _, x in ipairs(o.options) do if x.value == val then return true end end
    return false
  end

  -- Apply saved settings (from hot reload or per-provider defaults). Applied
  -- sequentially with model first so a model switch cannot reset effort.
  local function apply_saved_settings(saved)
    if type(saved) ~= "table" then return end
    if saved.thought_bottom ~= nil then S.thought_bottom = saved.thought_bottom end
    if saved.thought_live ~= nil then S.thought_live = saved.thought_live end
    if saved.anim_preset and S.anim then S.anim.set_preset(saved.anim_preset) end
    if saved.anim_stream and S.anim then S.anim.configure({ stream = { mode = saved.anim_stream } }) end
    if saved.anim_thought and S.anim then S.anim.configure({ fold = { thought_style = saved.anim_thought } }) end
    local queue = {}
    local function enqueue_config(id, val)
      local o = acp.config[id]
      if o and o.id == id and has_opt(o, val) then
        queue[#queue + 1] = function(next_step)
          local cur = acp.config[id]
          if not (cur and cur.id == id and cur.currentValue ~= val and has_opt(cur, val)) then
            return next_step()
          end
          acp.request("session/set_config_option",
            { sessionId = acp.session_id, configId = id, value = val },
            function(err, res)
              if not err then
                cur.currentValue = val
                if res and res.configOptions then acp.take_config(res.configOptions) else show_settings() end
              end
              next_step()
            end)
        end
      end
    end
    if type(saved.config) == "table" then
      if saved.config.model ~= nil then enqueue_config("model", saved.config.model) end
      for id, val in pairs(saved.config) do
        if id ~= "model" then enqueue_config(id, val) end
      end
    end
    if saved.model and not (saved.config and saved.config.model)
        and acp.models and acp.models.currentModelId and acp.models.currentModelId ~= saved.model then
      queue[#queue + 1] = function(next_step)
        acp.request("session/set_model", { sessionId = acp.session_id, modelId = saved.model }, function(err)
          if not err then acp.models.currentModelId = saved.model; show_settings() end
          next_step()
        end)
      end
    end
    if saved.mode and not (saved.config and saved.config.mode)
        and acp.modes and acp.modes.currentModeId and acp.modes.currentModeId ~= saved.mode then
      queue[#queue + 1] = function(next_step)
        acp.request("session/set_mode", { sessionId = acp.session_id, modeId = saved.mode }, function(err)
          if not err then acp.modes.currentModeId = saved.mode; show_settings() end
          next_step()
        end)
      end
    end
    local i = 0
    local function run_next()
      i = i + 1
      if queue[i] then queue[i](run_next) end
    end
    run_next()
  end

  local function restore_settings(is_new)
    local resume = vim.env.HELLION_RESUME
    local path = resume and (resume .. ".settings")
    if path and vim.uv.fs_stat(path) then
      local raw = table.concat(vim.fn.readfile(path), "\n")
      os.remove(path)
      local ok, saved = pcall(vim.json.decode, raw, NULL_IS_NIL)
      if ok and type(saved) == "table" then return apply_saved_settings(saved) end
    end
    if is_new then
      local prov = read_defaults()[provider_key()]
      if type(prov) == "table" then apply_saved_settings(prov) end
    end
  end

  local function apply_session_meta(sres, is_new)
    settle(main)
    acp.settle_tools(true)
    acp.models = sres and sres.models or acp.models or {}
    acp.modes = sres and sres.modes or acp.modes or {}
    if sres and sres.configOptions then acp.take_config(sres.configOptions) end
    show_settings()
    restore_settings(is_new)
    S.hook = { state = "idle", activity = "", updated = os.time() }
    report_state(S.acp_label, "idle", acp.session_id)
    acp.titles = {}
    acp.lookup_title()
    fetch_quota()
    S.redraw()
  end

  -- A loaded session's messages come without their times. Claude keeps them
  -- in its session file: your messages by uuid, its own by message id, tool
  -- calls by id. Other agents' sessions keep the time they were shown.
  function acp.real_times()
    if not acp.session_id then return end
    local files = vim.fn.glob(vim.env.HOME .. "/.claude*/projects/*/" .. acp.session_id .. ".jsonl", true, true)
    if #files == 0 then return end
    local at = {}
    for line in io.lines(files[1]) do
      local ts = line:match('"timestamp":"([^"]+)"')
      if ts then
        local y, mo, d, h, mi, sec = ts:match("(%d+)-(%d+)-(%d+)T(%d+):(%d+):(%d+)")
        if y then
          -- UTC in the file: local time for the transcript
          local t = os.time({ year = y, month = mo, day = d, hour = h, min = mi, sec = sec })
          local utc_off = os.time() - os.time(os.date("!*t"))
          local hm = os.date("%H:%M", t + utc_off)
          local uuid = line:match('^{[^{]-"uuid":"([^"]+)"') or line:match('"uuid":"([^"]+)"')
          if uuid then at[uuid] = at[uuid] or hm end
          local mid = line:match('"message":{[^{]-"id":"(msg_[^"]+)"')
          if mid then at[mid] = at[mid] or hm end
          for tid in line:gmatch('"type":"tool_use","id":"([^"]+)"') do at[tid] = at[tid] or hm end
        end
      end
    end
    for _, it in ipairs(acp.main) do
      local hm = at[it.uuid or ""] or at[it.mid or ""] or (it.kind == "tool" and at[it.id])
      if hm then it.ts = hm end
    end
    if S.invalidate then S.invalidate() else S.cache = {} end
  end

  -- Native Rewind (code checkpoints + ACP fork)-------------------------
  local function rewind_end()
    S.rewind = nil
    S.redraw()
  end

  local function start_rewind()
    if S.rewind then return rewind_end() end
    local l = api.nvim_win_get_cursor(S.win)[1]
    local m = api.nvim_get_current_win() == S.win and S.marks[l]
    while m and m.kind == "user" and m.off > 0 and l > 1 do l = l - 1; m = S.marks[l] end
    if not (m and m.kind == "user" and m.item) then
      return vim.notify("Put the cursor on a message of yours to rewind to")
    end
    if S.effective() ~= "idle" then
      return vim.notify("Agent is working: rewind once it is done")
    end
    if S.view then return vim.notify("Rewind from the session, not from a subagent's view") end
    local n = 0
    for _, it in ipairs(acp.main) do
      if it.kind == "user" then n = n + 1 end
      if it == m.item then break end
    end
    -- what the code would go back to: shown under the choices before anything is written
    local plan, why = nil, "no code checkpoints"
    if S.checkpoints then plan, why = S.checkpoints.plan(acp.session_id, n) end
    local has_code = false -- (files listed only to say they cannot be put back do not count)
    for _, f in ipairs(plan and plan.files or {}) do
      if f.action ~= "skip" then has_code = true end
    end
    -- the conversation: cut by the agent at the message's cursor; before your
    -- first message there is nothing to keep, so a fresh session does it.
    -- When the agent has no cursor here (e.g. agy, or an interrupted turn),
    -- still let you drop it from the transcript and edit the message.
    local conv = m.item.cursor and "cursor" or (n == 1 and "fresh") or "local"
    local opts = {}
    if conv == "local" then
      if has_code then opts[#opts + 1] = "Restore code and edit message" end
      opts[#opts + 1] = "Edit message"
      if has_code then opts[#opts + 1] = "Restore code" end
    else
      if has_code then opts[#opts + 1] = "Restore code and conversation" end
      opts[#opts + 1] = "Restore conversation"
      if has_code then opts[#opts + 1] = "Restore code" end
    end
    opts[#opts + 1] = "Never mind"
    local notes = {}
    if not has_code then notes[#notes + 1] = plan and "no code changed since" or why end
    if conv == "local" then
      notes[#notes + 1] = m.item.interrupted
        and "interrupted turn · puts message back in compose"
        or "agent cannot cut its own context · puts message back in compose"
    elseif conv == "fresh" then
      notes[#notes + 1] = "conversation: your first message, so a new session"
    end
    S.rewind = { item = m.item, n = n, conv = conv, state = "choose", options = opts, sel = 1, epoch = 1,
      has_code = has_code, files = plan and #plan.files > 0 and plan.files or nil,
      note = #notes > 0 and table.concat(notes, " · ") or nil }
    S.redraw()
    vim.schedule(function()
      for ln, mk in pairs(S.marks) do
        if mk.row and mk.row.rewind and mk.row.rewind.i == 1 and api.nvim_win_is_valid(S.win) then
          pcall(api.nvim_win_set_cursor, S.win, { ln, 0 })
          break
        end
      end
    end)
  end

  function S.rewind_click(at)
    local r = S.rewind
    if not (r and r.state == "choose") then return end
    local label = r.options[at.i]
    if at.cancel or not label or label:lower():find("never mind") then return rewind_end() end
    local do_code = label:lower():find("code") and r.has_code
    local do_conv = label:lower():find("conversation") or label:lower():find("edit")
    local target_item, n = r.item, r.n
    rewind_end()

    local sid = acp.session_id
    local function code()
      if not do_code then return end
      local ok, msg = S.checkpoints.restore(sid, n)
      vim.notify(msg, ok and vim.log.levels.INFO or vim.log.levels.WARN)
    end
    if not do_conv then return code() end

    -- the viewer follows only once the agent has cut its own context
    local function cut(new_sid)
      code() -- (before the checkpoints it reads from are dropped)
      if S.checkpoints then S.checkpoints.drop_from(sid, n) end
      if new_sid then acp.session_id = new_sid end
      local keep = {}
      for _, it in ipairs(acp.main) do
        if it == target_item then break end
        keep[#keep + 1] = it
      end
      acp.set_main(keep)
      acp.reset_turn()
      S.interrupted = nil
      if S.hook then S.hook.error = nil end
      if S.invalidate then S.invalidate(true) end
      S.redraw({ to_end = true })
      if S.compose_buf and api.nvim_buf_is_valid(S.compose_buf) then
        local clean = (target_item.text or ""):gsub('<pasted_content id="[^"]*">\n?', ""):gsub('\n?</pasted_content id="[^"]*">', "")
        if S.compose_set then S.compose_set(clean, target_item.images)
        else api.nvim_buf_set_lines(S.compose_buf, 0, -1, false, vim.split(clean, "\n")) end
        if S.compose_win and api.nvim_win_is_valid(S.compose_win) then
          api.nvim_set_current_win(S.compose_win)
          vim.cmd("startinsert!")
        end
      end
    end
    local REASONS = { busy = "the agent is working", backgroundWork = "background work is still running",
      beforeCompaction = "that message is before a compaction" }
    if r.conv == "fresh" then
      acp.request("session/new", { cwd = cwd, mcpServers = {} }, function(err, res)
        if err or not (res and res.sessionId) then
          return vim.notify("Rewind failed: " .. tostring(err and err.message or "no session"), vim.log.levels.WARN)
        end
        apply_session_meta(res, true)
        cut(res.sessionId)
      end)
    elseif r.conv == "local" then
      cut()
    else
      acp.request("_session/rewind", { sessionId = sid, cursorId = target_item.cursor }, function(err, res)
        if err then return vim.notify("Rewind failed: " .. tostring(err.message), vim.log.levels.WARN) end
        if not (res and res.rewound) then
          local why = res and res.reason
          return vim.notify("The agent did not rewind: " .. (REASONS[why] or tostring(why)), vim.log.levels.WARN)
        end
        cut()
      end)
    end
  end

  api.nvim_create_autocmd({ "CursorMoved", "WinEnter" }, { buffer = S.buf, callback = function()
    local r = S.rewind
    if not (r and r.state == "choose") then return end
    local mk = api.nvim_get_current_win() == S.win and S.marks[api.nvim_win_get_cursor(S.win)[1]]
    local at = mk and mk.row and mk.row.rewind
    if at and at.i ~= r.sel then
      r.sel, r.epoch = at.i, (r.epoch or 0) + 1
      S.redraw()
    end
  end })
  vim.keymap.set("n", "<Esc>", function()
    if S.panel then return picker.close(S) end
    if S.rewind then return rewind_end() end
    vim.cmd("nohlsearch")
  end, { buffer = S.buf, desc = "Close panel / cancel rewind" })
  for d = 1, 9 do
    vim.keymap.set("n", tostring(d), function()
      if S.panel and S.panel.kind == "pick" and d <= #(S.panel.items or {}) then
        return picker.pick(S, d)
      end
      if S.rewind and S.rewind.state == "choose" and d <= #S.rewind.options then
        return S.rewind_click({ i = d })
      end
      api.nvim_feedkeys(tostring(d), "n", false)
    end, { buffer = S.buf, desc = "Panel / rewind: pick choice " .. d })
  end

  -- Inline transcript panels (model, effort, mode, usage, settings, sessions) --
  local settings_menu, pick_session, new_session

  local function set_config(id, title, val, on_done)
    local o = acp.config[id]
    if not o then return false end
    local cid = o.id or id
    local prev_effort = cid == "model" and acp.config.effort and acp.config.effort.currentValue or nil
    local effort_id = cid == "model" and acp.config.effort and acp.config.effort.id or nil
    acp.request("session/set_config_option", { sessionId = acp.session_id, configId = cid, value = val }, function(err, res)
      if err then return vim.notify(title .. ": " .. tostring(err.message), vim.log.levels.ERROR) end
      o.currentValue = val
      save_default("config", cid, val)
      if res and res.configOptions then acp.take_config(res.configOptions) else show_settings() end
      if prev_effort and effort_id and acp.config.effort and acp.config.effort.currentValue ~= prev_effort
          and has_opt(acp.config.effort, prev_effort) then
        acp.request("session/set_config_option", { sessionId = acp.session_id, configId = effort_id, value = prev_effort }, function(e2, r2)
          if not e2 then
            if acp.config.effort then acp.config.effort.currentValue = prev_effort end
            if r2 and r2.configOptions then acp.take_config(r2.configOptions) else show_settings() end
          end
        end)
      end
      if on_done then on_done() else vim.notify(title .. ": " .. option_name(o)) end
    end)
    return true
  end

  -- a setting from the list of its values; the agent changes it
  local function pick_config(id, title, extra_opts)
    local o = acp.config[id]
    local items, init = {}, 1
    for i, x in ipairs(o.options or {}) do
      local cur = x.value == o.currentValue
      if cur then init = i end
      items[#items + 1] = { label = x.name or x.value, desc = x.description, value = x, current = cur }
    end
    local opts = { title = title, items = items, initial = init, on_pick = function(x)
      set_config(id, title, x.value)
    end }
    for k, v in pairs(extra_opts or {}) do opts[k] = v end
    picker.open(S, opts)
  end

  local function effort_bar_extra()
    local o = acp.config.effort
    if not (o and o.options and #o.options > 0) then return nil end
    local text, hls = "  Effort:  ", { { 2, 9, "HellionDim" } }
    for i, x in ipairs(o.options) do
      if i > 1 then
        local sep = " · "
        hls[#hls + 1] = { #text, #text + #sep, "HellionRule" }
        text = text .. sep
      end
      local cur = x.value == o.currentValue
      local lbl = cur and ("[" .. (x.name or x.value) .. "]") or (x.name or x.value)
      hls[#hls + 1] = { #text, #text + #lbl, cur and "HellionHeading" or "HellionDim" }
      text = text .. lbl
    end
    return { { text = text, hls = hls } }
  end

  local function step_effort(delta)
    local o = acp.config.effort
    if not (o and o.options and #o.options > 0) then return end
    local idx = 1
    for i, x in ipairs(o.options) do
      if x.value == o.currentValue then idx = i; break end
    end
    local next_i = math.max(1, math.min(#o.options, idx + delta))
    if next_i == idx then return end
    set_config("effort", "Effort", o.options[next_i].value, function()
      picker.refresh(S)
    end)
  end

  local function pick_model()
    local has_effort = acp.config.effort and acp.config.effort.options and #acp.config.effort.options > 0
    local effort_opts = has_effort and {
      extra = effort_bar_extra,
      footer = "j/k move · <CR>/1-9 pick · ←/→ effort · Esc close",
      on_left = function() step_effort(-1) end,
      on_right = function() step_effort(1) end,
    } or nil
    if acp.config.model then return pick_config("model", "Model", effort_opts) end
    local list = acp.models and acp.models.availableModels or {}
    local items = {}
    local init = 1
    for i, m in ipairs(list) do
      local cur = m.modelId == acp.models.currentModelId
      if cur then init = i end
      items[#items + 1] = { label = m.name or m.modelId, value = m, current = cur }
    end
    local opts = {
      title = "Model",
      items = items,
      initial = init,
      empty = "No models advertised by ACP server",
      on_pick = function(choice)
        acp.request("session/set_model", { sessionId = acp.session_id, modelId = choice.modelId }, function(err)
          if err then return vim.notify("Model switch failed: " .. tostring(err.message), vim.log.levels.ERROR) end
          acp.models.currentModelId = choice.modelId
          save_default("model", nil, choice.modelId)
          show_settings()
        end)
      end,
    }
    for k, v in pairs(effort_opts or {}) do opts[k] = v end
    picker.open(S, opts)
  end

  local function pick_mode()
    if acp.config.mode then return pick_config("mode", "Mode") end
    local list = acp.modes and acp.modes.availableModes or {}
    local items = {}
    local init = 1
    for i, m in ipairs(list) do
      local cur = m.id == acp.modes.currentModeId
      if cur then init = i end
      items[#items + 1] = { label = m.name or m.id, desc = m.description, value = m, current = cur }
    end
    picker.open(S, {
      title = "Mode",
      items = items,
      initial = init,
      empty = "No modes advertised by ACP server",
      on_pick = function(choice)
        acp.request("session/set_mode", { sessionId = acp.session_id, modeId = choice.id }, function(err)
          if err then return vim.notify("Mode switch failed: " .. tostring(err.message), vim.log.levels.ERROR) end
          acp.modes.currentModeId = choice.id
          save_default("mode", nil, choice.id)
          show_settings()
        end)
      end,
    })
  end

  -- Plan usage (Claude's /usage), fetched live via quota/status when supported
  local function open_usage_picker()
    local items = {}
    for _, pool in ipairs(acp.quota or {}) do
      for _, m in ipairs(pool.meters or {}) do
        local when = m.resetsAt and parse_iso_utc(m.resetsAt)
        local when_str = when and os.date(when - os.time() < 86400 and "%H:%M" or "%a %H:%M", when)
        local pct_val = m.usedPercent
        local pct_str = pct_val and ("%d%% used"):format(math.floor(pct_val + 0.5)) or (m.status or pool.state or "")
        local prefix = (pool.poolId ~= "plan" and pool.label) and (pool.label .. " · ") or ""
        items[#items + 1] = {
          label = prefix .. (m.label or m.meterId or "?"),
          pct = pct_val,
          desc = pct_str .. (when_str and (" · resets " .. when_str) or ""),
        }
      end
    end
    picker.open(S, { kind = "usage", title = "Usage", items = items, empty = "The agent has not reported usage yet" })
  end
  local function show_usage()
    if acp.usage_cli or (acp.capabilities and acp.capabilities.quota) then
      fetch_quota(function() open_usage_picker() end)
    else
      open_usage_picker()
    end
  end

  -- Provider accounts (hellion.accounts): switching restarts Hellion on the
  -- same session with the agent pointed at the other account.
  local function acct_provider() return S.acp_label or "claude" end

  local function switch_account(acct)
    if not acct then return end
    if acct.current then
      return vim.notify("Already using account: " .. (accounts.label(acct, false) or acct.name))
    end
    if S.effective and S.effective() ~= "idle" then
      return vim.notify("Switch account: wait for the turn to end, or stop it first", vim.log.levels.WARN)
    end
    if S.reload then
      return S.reload({ account = acct })
    end
    vim.notify("Switching account requires launching via hellion", vim.log.levels.WARN)
  end

  local function pick_account()
    local list = accounts.list(acct_provider())
    local items, init = {}, 1
    for i, a in ipairs(list) do
      if a.current then init = i end
      items[#items + 1] = {
        label = a.name,
        desc = accounts.describe(a),
        value = a,
        current = a.current,
      }
    end
    picker.open(S, {
      title = "Account (" .. acct_provider() .. ")",
      items = items,
      initial = init,
      empty = "No " .. acct_provider() .. " accounts found",
      on_pick = switch_account,
    })
  end

  local function match_option(o, query)
    if not (o and o.options) then return nil end
    local q = query:lower()
    for _, x in ipairs(o.options) do
      if (x.value or ""):lower() == q or (x.name or ""):lower() == q then return x.value end
    end
    for _, x in ipairs(o.options) do
      if (x.value or ""):lower():find(q, 1, true) or (x.name or ""):lower():find(q, 1, true) then return x.value end
    end
  end

  -- Intercept bare UI slash commands (/model, /effort, /mode, /fast, /usage,
  -- /resume, /config) so they open Hellion's native floating pickers instead of
  -- dumping raw CLI usage text into the transcript; /clear starts a new session.
  function acp.local_slash(text)
    local cmd, arg = text:match("^/([%w_%-]+)%s*(.-)%s*$")
    if not cmd then return false end
    cmd = cmd:lower()
    local function open(fn) vim.schedule(fn); return true end
    if cmd == "usage" then return open(show_usage)
    elseif cmd == "config" or cmd == "settings" then return open(settings_menu)
    elseif (cmd == "resume" or cmd == "sessions") and arg == "" then return open(pick_session)
    elseif (cmd == "clear" or cmd == "reset" or cmd == "new") and arg == "" then
      if S.effective and S.effective() ~= "idle" then
        vim.notify("/" .. cmd .. ": wait for the turn to end, or stop it first", vim.log.levels.WARN)
        return true
      end
      return open(function() new_session() end)
    elseif cmd == "model" then
      if arg == "" then return open(pick_model) end
      local v = match_option(acp.config.model, arg)
      if v then return set_config("model", "Model", v) end
      for _, m in ipairs((acp.models and acp.models.availableModels) or {}) do
        if (m.modelId or ""):lower() == arg:lower() or (m.name or ""):lower():find(arg:lower(), 1, true) then
          acp.request("session/set_model", { sessionId = acp.session_id, modelId = m.modelId }, function(err)
            if err then return vim.notify("Model switch failed: " .. tostring(err.message), vim.log.levels.ERROR) end
            acp.models.currentModelId = m.modelId
            show_settings()
            vim.notify("Model: " .. (m.name or m.modelId))
          end)
          return true
        end
      end
      return false
    elseif cmd == "effort" and acp.config.effort then
      if arg == "" then return open(function() pick_config("effort", "Effort") end) end
      local v = match_option(acp.config.effort, arg)
      if v then return set_config("effort", "Effort", v) end
      return false
    elseif cmd == "mode" then
      if arg == "" then return open(pick_mode) end
      local v = match_option(acp.config.mode, arg)
      if v then return set_config("mode", "Mode", v) end
      return false
    elseif cmd == "fast" and acp.config.fast then
      if arg == "" then return open(function() pick_config("fast", "Fast mode") end) end
      local v = match_option(acp.config.fast, arg)
      if v then return set_config("fast", "Fast mode", v) end
      return false
    elseif cmd == "account" and accounts.supports(acct_provider()) then
      if arg == "" then return open(pick_account) end
      local target = accounts.find(acct_provider(), arg)
      if not target then
        vim.notify("Unknown " .. acct_provider() .. " account: " .. arg, vim.log.levels.WARN)
        return true
      end
      return open(function() switch_account(target) end)
    end
    return false
  end

  acp.show_usage = show_usage
  acp.fetch_quota = fetch_quota

  -- What Claude's own dialogs did (/model, /effort, /usage…): one menu of the
  -- agent's settings, each a picker
  settings_menu = function()
    local items = {}
    local function add(label, desc, fn) items[#items + 1] = { label = label, desc = desc, value = fn } end
    if acp.config.model or (acp.models and acp.models.availableModels) then
      add("Model", acp.config.model and option_name(acp.config.model) or acp.models.currentModelId, pick_model)
    end
    if acp.config.effort then add("Effort", option_name(acp.config.effort), function() pick_config("effort", "Effort") end) end
    if acp.config.mode or (acp.modes and acp.modes.availableModes) then
      add("Mode", acp.config.mode and option_name(acp.config.mode) or acp.modes.currentModeId, pick_mode)
    end
    if acp.config.fast then add("Fast mode", option_name(acp.config.fast), function() pick_config("fast", "Fast mode") end) end
    for id, o in pairs(acp.config) do
      if not ({ model = 1, effort = 1, mode = 1, fast = 1 })[id] and o.type == "select" then
        add(o.name or id, option_name(o), function() pick_config(id, o.name or id) end)
      end
    end
    if acp.quota or acp.usage_cli or (acp.capabilities and acp.capabilities.quota) then add("Usage", "plan limits", show_usage) end
    if accounts.supports(acct_provider()) then
      local cur = accounts.current(acct_provider())
      add("Account", accounts.label(cur, false) or cur.name, pick_account)
    end
    add("Live thoughts", S.thought_live and "expanded" or "collapsed", function()
      S.thought_live = not S.thought_live
      vim.notify("Live thoughts: " .. (S.thought_live and "expanded" or "collapsed"))
      S.redraw()
    end)
    add("Thought bar", S.thought_bottom and "bottom (fade)" or "top", function()
      S.thought_bottom = not S.thought_bottom
      vim.notify("Thought bar: " .. (S.thought_bottom and "bottom (fade)" or "top"))
      S.redraw()
    end)
    if S.anim then
      add("Animations", S.anim.cfg.preset, function()
        local next_cfg = S.anim.cycle_preset()
        if next_cfg then vim.notify("Animations: " .. next_cfg.preset) end
      end)
      add("Stream reveal", S.anim.cfg.stream.mode, function()
        local next_cfg = S.anim.cycle_stream_mode()
        if next_cfg then vim.notify("Stream reveal: " .. next_cfg.stream.mode) end
      end)
      add("Thought close", S.anim.cfg.fold.thought_style, function()
        local next_cfg = S.anim.cycle_thought_style()
        if next_cfg then vim.notify("Thought close: " .. next_cfg.fold.thought_style) end
      end)
    end
    add("Sessions", "switch to another", function() acp.pick_session() end) -- (defined below)
    picker.open(S, { title = "Settings", items = items, on_pick = function(fn) vim.schedule(fn) end })
  end

  local function tag_pending_area(sid)
    local area = vim.env.HELLION_PENDING_AREA
    if not (sid and sid ~= "" and area and area ~= "") then return end
    vim.env.HELLION_PENDING_AREA = nil
    local root = S.root or vim.env.HELLION_ROOT
    if not root then return end
    vim.system({ "python3", root .. "/sessions.py", "set", S.acp_label or "claude", sid, "--area", area, "--cwd", cwd })
  end

  -- a new session of the same agent in the same folder (the launcher's new,
  -- and /clear: the agents refuse /clear over ACP)
  new_session = function(area)
    vim.env.HELLION_PENDING_AREA = area or ""
    acp.fresh_session(nil)
    acp.request("session/new", { cwd = cwd, mcpServers = {} }, function(serr, sres)
      if serr then return vim.notify("ACP session/new failed: " .. tostring(serr.message), vim.log.levels.ERROR) end
      acp.session_id = sres and sres.sessionId
      tag_pending_area(acp.session_id)
      apply_session_meta(sres, true)
    end)
  end

  pick_session = function()
    local sessions_ui = require("hellion.sessions")
    sessions_ui.open({
      root = S.root or vim.env.HELLION_ROOT,
      win = S.win,
      cwd = cwd,
      current_sid = acp.session_id,
      on_close = function() acp.lookup_title(); S.redraw() end, -- (an alias may have changed)
      on_open = function(choice)
        if api.nvim_win_is_valid(S.win) and api.nvim_buf_is_valid(S.buf) then
          api.nvim_win_set_buf(S.win, S.buf)
        end
        local cur_acct = accounts.current(choice.provider)
        local same_acct = not choice.account or not cur_acct or (choice.account.config_dir or "") == (cur_acct.config_dir or "")
        local same_env = choice.provider == S.acp_label and (choice.cwd or cwd) == cwd and same_acct
        if choice.mode == "resume" and same_env and choice.id then
          if choice.id == acp.session_id then return S.redraw() end
          local was = acp.session_id
          acp.fresh_session(choice.id)
          acp.turn_n = nil -- (replayed history records no checkpoints)
          acp.request("session/load", { sessionId = choice.id, cwd = cwd, mcpServers = {} }, function(lerr, lres)
            if lerr then
              acp.session_id = was
              return vim.notify("session/load failed: " .. tostring(lerr.message), vim.log.levels.ERROR)
            end
            apply_session_meta(lres)
          end)
          return
        end
        if choice.mode == "new" and same_env then return new_session(choice.area) end
        -- Different provider, cwd or account: hand off through hellion.sh's exit-75 reload loop
        local resume = vim.env.HELLION_RESUME
        if resume and resume ~= "" then
          if choice.area and choice.area ~= "" then vim.env.HELLION_PENDING_AREA = choice.area end
          vim.fn.writefile(accounts.env_lines(choice.account), resume .. ".env")
          vim.fn.writefile({
            choice.provider or "claude",
            choice.cwd or cwd,
            choice.mode == "resume" and (choice.id or "") or "",
          }, resume .. ".target")
          vim.cmd("cquit! 75")
          return
        end
        vim.notify("Switching provider/folder requires launching via hellion.sh --launch / --acp", vim.log.levels.WARN)
        S.redraw()
      end,
    })
  end

  -- Spawn ACP subprocess & initialize -----------------------------------------
  acp.job = vim.fn.jobstart(acp_cmd, {
    cwd = cwd,
    -- (integrations may change it: herdr keeps the provider from speaking for the pane)
    env = events.filter("provider_env", vim.fn.environ()),
    clear_env = true,
    on_stdout = function(_, data)
      if not data then return end
      for i, chunk in ipairs(data) do
        if i == 1 then stream_buf = stream_buf .. chunk
        else
          local line = stream_buf
          stream_buf = chunk
          vim.schedule(function() on_line(line) end)
        end
      end
    end,
    on_exit = function(_, code)
      acp.job = nil
      if code ~= 0 then
        vim.schedule(function() vim.notify("ACP process exited (" .. code .. ")", vim.log.levels.WARN) end)
      end
    end,
  })

  acp.request("initialize", {
    protocolVersion = 1,
    clientCapabilities = {
      fs = { readTextFile = false, writeTextFile = false }, terminal = false,
      -- where each of your messages can be cut (cursor_update), and Claude's
      -- adapter's _session/rewind, which cuts the agent's own context there.
      -- An agent that knows neither ignores both.
      -- (vim.empty_dict: an empty Lua table goes out as [], which the agent
      -- reads as "not supported")
      session = { cursors = vim.empty_dict(), compaction = vim.empty_dict() },
      elicitation = { form = vim.empty_dict() }, -- Claude's questions, as forms
      subagents = vim.empty_dict(),
      _meta = { jetbrains = { air = { version = 1, capabilities = { "sessionRewind", "asyncTasks",
        "nativeSubagentSessions", "backgroundSubagents", "loadReplayEnd" } } } },
    },
    clientInfo = { name = "hellion", version = "0.2.0" },
  }, function(err, res)
    if err then return vim.notify("ACP initialize failed: " .. tostring(err.message), vim.log.levels.ERROR) end
    acp.capabilities = res and (res.agentCapabilities or res.capabilities)
    -- what Hellion's own extension of the adapter adds (adapters/<agent>/)
    acp.ext = {}
    local hm = res and res._meta and res._meta.hellion
    for _, e in ipairs(hm and hm.extensions or {}) do acp.ext[e] = true end
    acp.agent_info = res and res.agentInfo or {}
    -- what of the JetBrains Air protocol the agent speaks (Claude's adapter:
    -- tasks, subagent sessions, _session/rewind)
    acp.air = {}
    local am = res and res._meta and res._meta.jetbrains and res._meta.jetbrains.air
    for _, c in ipairs(am and am.capabilities or {}) do acp.air[c] = true end
    acp.usage_cli = agent_kind(S) == "agy" and not (acp.capabilities and acp.capabilities.quota) or nil
    if S.refresh_keys then S.refresh_keys() end -- what the keys can do is known now
    acp.steering = res and res._meta and res._meta.steering and res._meta.steering.supported
    local resume_sid = vim.env.HELLION_SESSION_ID
    if resume_sid and resume_sid ~= "" and acp.capabilities and acp.capabilities.loadSession then
      acp.session_id = resume_sid -- (the replay comes ahead of the answer)
      acp.turn_n = nil -- (replayed history records no checkpoints)
      acp.request("session/load", { sessionId = resume_sid, cwd = cwd, mcpServers = {} }, function(lerr, lres)
        if lerr then
          vim.notify("Could not resume session " .. resume_sid .. " (" .. tostring(lerr.message) .. "); starting a new one", vim.log.levels.WARN)
          acp.fresh_session(nil)
          acp.request("session/new", { cwd = cwd, mcpServers = {} }, function(serr, sres)
            if serr then return vim.notify("ACP session/new failed: " .. tostring(serr.message), vim.log.levels.ERROR) end
            acp.session_id = sres and sres.sessionId
            tag_pending_area(acp.session_id)
            apply_session_meta(sres)
          end)
        else
          acp.session_id = resume_sid
          apply_session_meta(lres)
        end
      end)
    else
      acp.request("session/new", { cwd = cwd, mcpServers = {} }, function(serr, sres)
        if serr then return vim.notify("ACP session/new failed: " .. tostring(serr.message), vim.log.levels.ERROR) end
        acp.session_id = sres and sres.sessionId
        apply_session_meta(sres, true)
      end)
    end
  end)

  acp.pick_session = pick_session
  S.driver_actions = {
    interrupt = function()
      acp.cancel_asks()
      if acp.session_id then acp.notify("session/cancel", { sessionId = acp.session_id }) end
    end,
    model = pick_model,
    mode = pick_mode,
    dialog = function() settings_menu() end,
    background = function() -- Claude's Ctrl+B
      if not (acp.ext and acp.ext.background) then
        return vim.notify("This agent can't send running work to the background (no Hellion extension for it)", vim.log.levels.WARN)
      end
      if S.effective() == "idle" then return vim.notify("Nothing is running") end
      acp.request("_session/async_task/stop", { sessionId = acp.session_id, asyncTaskId = "hellion:background" }, function(err, res)
        if err then return vim.notify("Background failed: " .. tostring(err.message), vim.log.levels.WARN) end
        if res and res.reason then return vim.notify("Background failed: " .. tostring(res.reason), vim.log.levels.WARN) end
        vim.notify(res and res.backgrounded and "Sent to the background" or "Nothing running could go to the background")
      end)
    end,
    voice = function()
      vim.notify("Voice input is not supported over ACP yet", vim.log.levels.WARN)
    end,
    sessions = pick_session,
    rewind = start_rewind,
    rewind_pick = function(at) return S.rewind_click(at) end,
    rewind_cancel = rewind_end,
  }
end

return M

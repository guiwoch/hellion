-- Status bar: live activity, session facts (from the driver), and timers.
local api = vim.api
local md = require("hellion.markdown")
local accounts = require("hellion.accounts")
local width, clock = md.width, md.clock

local M = {}

local function esc(text) return (tostring(text or ""):gsub("%%", "%%%%")) end

local function level(pct)
  return pct >= 80 and "HellionToolError" or pct >= 50 and "HellionHeading" or "HellionDim"
end

local function resets(at)
  if not at then return "" end
  local left = at - os.time()
  if left <= 0 then return "" end
  return " ↻" .. os.date(left < 86400 and "%H:%M" or "%a", at)
end

local function fit(s, room)
  if not room or room < 8 or width(s) <= room then return s end
  local n = vim.fn.strchars(s)
  while n > 1 and width(vim.fn.strcharpart(s, 0, n)) > room - 1 do n = n - 1 end
  return vim.fn.strcharpart(s, 0, n) .. "…"
end

function M.attach(S)
  local acct_provider = S.acp_label or "claude"

  S.spinner = { "⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏" }
  S.hook = {}
  S.recording = false

  local status, branches = {}, {}
  local frame, last_bar = 0, nil

  -- Allows non-file drivers (like ACP) to push live session facts directly.
  function S.set_status(patch)
    status = vim.tbl_deep_extend("force", status, patch or {})
    local dir = vim.tbl_get(status, "workspace", "current_dir") or status.cwd
    if dir and branches[dir] == nil then
      branches[dir] = false
      vim.system({ "git", "-C", dir, "symbolic-ref", "--short", "HEAD" },
        { text = true, env = { GIT_OPTIONAL_LOCKS = "0" } }, function(res)
          branches[dir] = res.code == 0 and vim.trim(res.stdout) or false
          last_bar = nil
        end)
    end
    last_bar = nil
  end

  -- what the agent is doing, as the driver says
  function S.effective()
    return S.hook.state or "idle"
  end

  function S.pending_ask()
    local list = S.saved and S.saved.items or S.items
    for i = #list, math.max(1, #list - 200), -1 do
      local it = list[i]
      if it.kind == "tool" and it.ask then return not it.output and it or nil end
    end
  end

  function S.session_state()
    local st = S.effective()
    return st == "working" and S.hook.since and ("working " .. clock(os.time() - S.hook.since)) or st
  end

  -- The agent's state, as one row at the end of the history (drawn by the
  -- timer in init.lua, made by render.lua). Every state lives here, none on
  -- the rule: working, compacting, waiting, answering, recording, and how the
  -- last work ended (done, interrupted, error). Nothing here reads one agent's own
  -- fields: only what every driver already gives (S.hook: state, since,
  -- activity, last_turn, error), and the user's interrupt, which contract.action
  -- marks in S.interrupted (cleared once the next work starts).
  -- The compaction at the end of the history that has not finished: while the
  -- agent compacts, or after an interrupt that left it without a result. It
  -- shows on the status row, and its divider waits until it is done.
  function S.compaction_running(turn)
    if turn ~= S.turns[#S.turns] then return false end
    local st = S.row_state()
    return st == "compacting" or (st == "interrupted" and turn.user.post == nil)
  end

  function S.row_state()
    if S.recording then return "recording" end
    local st = S.effective()
    if st == "waiting" then return S.ASK.typing and "answering" or "waiting" end
    if st == "working" or st == "compacting" then
      S.end_stamp = nil
      if S.interrupted and S.interrupted.ended then S.interrupted = nil end -- (new work after it)
      return (S.hook.activity == "compacting" or st == "compacting") and "compacting" or "working"
    end
    if st == "idle" and (S.hook.last_turn or S.hook.error) then
      if S.interrupted then S.interrupted.ended = true end
      -- The end belongs to the history it ended in: once that is cut back
      -- (a rewind), there is no end of work to report.
      local n = #S.items
      local stamp = S.end_stamp
      if not stamp then
        stamp = { n = n, id = n > 0 and S.items[n].id or nil }
        S.end_stamp = stamp
      end
      if n < stamp.n or (stamp.id and S.items[stamp.n] and S.items[stamp.n].id ~= stamp.id) then return nil end
      if S.interrupted then return "interrupted" end
      return S.hook.error and "error" or "done"
    end
  end

  -- chunks for the row's virtual text, and whether they change with time
  function S.row_chunks(spin, thought_glyph)
    local state = S.row_state()
    if not state then return nil, false end
    local dim, since = "HellionDim", S.hook.since
    local function elapsed(n) return n and ("  " .. clock(n)) or "" end
    local chunks, animated = {}, false
    local function add(text, hl) chunks[#chunks + 1] = { text, hl } end
    local speed = S.speed_text and S.speed_text() or ""
    local speed_str = speed ~= "" and ("  ·  " .. speed) or ""
    local avail = (S.win and api.nvim_win_is_valid(S.win)) and (api.nvim_win_get_width(S.win) - 4) or nil
    local activity = state ~= "compacting" and S.hook.activity or ""
    if S.thought_bottom and state == "working" and S.tail_live == "thought" then
      local g = thought_glyph or { "∴", "HellionToolName" }
      add(g[1] .. " ", g[2])
      add("Thinking", "HellionToolName")
      add(elapsed(since and os.time() - since), dim)
      animated = true
      activity = ""
    elseif state == "working" or state == "compacting" then
      add(spin .. " ", "HellionToolName")
      add(state .. elapsed(since and os.time() - since), dim)
      animated = true
      if state == "working" and (S.tail_live == "tool" or S.tail_live == "thought") then activity = "" end
      local last = S.turns[#S.turns]
      local c = state == "compacting" and last and last.user and last.user.kind == "compact" and last.user
      if c then
        add("  ·  " .. (c.trigger == "auto" and "auto" or "by you"), dim)
        if c.pre then add(("  ·  ctx %dk →"):format(math.floor(c.pre / 1000 + 0.5)), dim) end
      end
    elseif state == "waiting" then
      local p = S.pending_ask()
      if p then
        add("? ", "HellionHeading")
        add((p.ask and p.ask.permission) and "approval needed" or "question", "HellionHeading")
      else
        add("⚠ waiting for you", "DiagnosticWarn")
      end
      add(elapsed(since and os.time() - since), dim)
      animated = true
    elseif state == "answering" then
      local t = S.ASK.typing
      local q = t and t.item.ask.questions[t.q]
      add("✎ ", "HellionHeading")
      add("answering" .. ((q and q.header ~= "") and ("  ·  " .. q.header) or ""), dim)
      activity = ""
    elseif state == "recording" then
      add("● ", "DiagnosticError")
      add("recording  ·  <leader>av to stop", dim)
      activity = ""
    elseif state == "error" then
      local el = S.hook.last_turn and elapsed(S.hook.last_turn) or ""
      local room = avail and (avail - 2 - width(el) - width(speed_str)) or nil
      add("✗ ", "DiagnosticError")
      add(fit(S.hook.error, room), "DiagnosticError")
      if el ~= "" then add(el, dim) end
      activity = ""
    else -- done, interrupted
      add(state == "done" and "✓ " or "✗ ", state == "done" and "HellionToolName" or "DiagnosticError")
      add(state .. elapsed(S.hook.last_turn), dim)
      activity = ""
    end
    if activity ~= "" then
      local used = 0
      for _, c in ipairs(chunks) do used = used + width(c[1]) end
      local room = avail and (avail - used - width("  ·  ") - width(speed_str)) or nil
      add("  ·  " .. fit(activity, room), "HellionToolHint")
    end
    if speed_str ~= "" then add(speed_str, dim) end
    return chunks, animated
  end

  local function info(with_name, squeeze)
    squeeze = squeeze or 0
    local parts, sep = {}, "%#HellionRule# · "
    local function add(s) if s and s ~= "" then parts[#parts + 1] = s end end
    if with_name and status.session_name then add("%#HellionNote#" .. esc(status.session_name)) end
    local dir = vim.tbl_get(status, "workspace", "current_dir") or status.cwd
    if dir and squeeze < 2 then
      local b = branches[dir]
      add("%#HellionBullet#" .. esc(vim.fn.fnamemodify(dir, ":t")) .. (b and ("%#HellionDim# (" .. esc(b) .. ")") or ""))
    end
    local model = vim.tbl_get(status, "model", "display_name")
    if model then
      local effort = squeeze < 1 and vim.tbl_get(status, "effort", "level") or nil
      add("%#HellionToolName#" .. esc(model) .. (effort and ("%#HellionDim# " .. effort) or "")
        .. (status.fast_mode and "%#HellionHeading# fast" or ""))
    end
    local ctx = vim.tbl_get(status, "context_window", "used_percentage")
    if ctx then
      local cells = squeeze < 2 and math.floor(ctx / 12.5 + 0.5) or 0
      add(("%%#HellionDim#ctx %%#%s#%s%%#HellionRule#%s %%#%s#%d%%%%"):format(level(ctx),
        string.rep("━", cells), squeeze < 2 and string.rep("─", 8 - cells) or "", level(ctx), ctx))
    end
    for _, lim in ipairs({ { "5h", "five_hour" }, { "7d", "seven_day" } }) do
      local l = vim.tbl_get(status, "rate_limits", lim[2])
      if l and l.used_percentage and squeeze < 4 then
        add(("%%#HellionDim#%s %%#%s#%d%%%%%%#HellionDim#%s"):format(lim[1], level(l.used_percentage),
          l.used_percentage, squeeze < 1 and resets(l.resets_at) or ""))
      end
    end
    if squeeze < 3 and accounts.supports(acct_provider) then
      local acct = accounts.current(acct_provider)
      if accounts.visible(acct) then
        local hl = acct.is_default and "HellionNote" or "HellionHeading"
        if squeeze >= 1 then
          add("%#" .. hl .. "#" .. esc(accounts.short(acct)))
        elseif acct.is_default then
          add("%#" .. hl .. "#" .. esc(acct.email or acct.name))
        elseif acct.email then
          add("%#" .. hl .. "#" .. esc(acct.name) .. " %#HellionDim#(" .. esc(acct.email) .. ")")
        else
          add("%#" .. hl .. "#" .. esc(acct.name))
        end
      end
    end
    return table.concat(parts, sep)
  end

  local function draw_bar()
    if not api.nvim_win_is_valid(S.win) then return end
    local cols = api.nvim_win_get_width(S.win)
    local line
    for _, try in ipairs({ { true, 70 }, { false, 70 }, { false, 40 }, { false, 20 }, { false, 20, 1 },
        { false, 0, 1 }, { false, 0, 2 }, { false, 0, 3 }, { false, 0, 4 } }) do
      line = "%#HellionRule#─" .. (S.T and S.T.badge() or "") .. " %#HellionRule#%=" .. info(try[1], try[3])
        .. "%#HellionRule# · %#HellionDim#%l/%L %#HellionRule#──"
      if api.nvim_eval_statusline(line:gsub("%%=", ""), { winid = S.win, maxwidth = 9999 }).width + 2 <= cols then break end
    end
    if line == last_bar then return end
    last_bar = line
    vim.wo[S.win].statusline = line
    vim.cmd("redrawstatus!")
  end

  if S.driver and S.driver.live_status then
    vim.uv.new_timer():start(0, 120, vim.schedule_wrap(draw_bar))
    if S.driver and S.driver.tasks then
      vim.uv.new_timer():start(500, 1000, vim.schedule_wrap(function()
        if S.T then S.T.count() end
      end))
    end
  end
end

return M

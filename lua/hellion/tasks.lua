-- Tasks sidebar (<leader>at): session, running subagents, and background shells.
local api = vim.api
local md = require("hellion.markdown")
local render = require("hellion.render")
local width, clock = md.width, md.clock

local M = {}

function M.attach(S)
  local T = {
    lines = {},
    ns = api.nvim_create_namespace("hellion_tasks"),
    SESSION = { id = "session" },
    agents_n = 0,
    shells_n = 0,
    LINGER = 30,
  }
  S.T = T
  S.tasks = { agents = {}, shells = {} }

  function T.open()
    return T.win and api.nvim_win_is_valid(T.win)
  end

  function T.draw()
    if not (T.buf and api.nvim_buf_is_valid(T.buf)) then return end
    local lines, hls = {}, {}
    local w = T.open() and api.nvim_win_get_width(T.win) - 2 or 48
    T.lines = {}
    local shown = S.view and S.view.it.id or "session"
    local function add(text, h, what)
      lines[#lines + 1] = text
      hls[#lines] = h or {}
      T.lines[#lines] = what
    end
    local function cut(t, room)
      if width(t) > room then return vim.fn.strcharpart(t, 0, math.max(0, room - 1)) .. "…" end
      return t
    end
    local function entry(icon, icon_hl, title, facts, what)
      local mark = what.id == shown and "▸ " or "  "
      title = cut(title, w - 4)
      local t = mark .. icon .. " " .. title
      local i = #mark + #icon + 1
      add(t, { { 0, #mark, "HellionHeading" }, { #mark, #mark + #icon, icon_hl },
        { i, #t, what.id == shown and "HellionBold" or "HellionText" } }, what)
      if facts ~= "" then
        facts = "    " .. cut(facts, w - 4)
        add(facts, { { 4, #facts, "HellionDim" } }, what)
      end
    end
    local state = S.session_state and S.session_state() or ""
    entry("●", state == "idle" and "HellionDim" or "HellionToolName", "Session", state, T.SESSION)
    local now = os.time()
    local function live(x) return T.all or not x.done or (x["end"] and now - x["end"] < T.LINGER) end
    local agents = vim.tbl_filter(live, S.tasks.agents or {})
    local shells = vim.tbl_filter(live, S.tasks.shells or {})
    if #agents + #shells == 0 then
      add("")
      add("  nothing in the background", { { 0, 28, "HellionDim" } })
    end
    if T.open() then
      vim.wo[T.win].statusline = "%#HellionRule#── %#HellionDim#tasks" .. (T.all and " · all" or "") .. " %#HellionRule#%="
    end
    if #agents > 0 then
      add("")
      add("Agents", { { 0, 6, "HellionHeading" } })
    end
    for _, a in ipairs(agents) do
      local facts = table.concat(vim.tbl_filter(function(x) return x ~= "" end, {
        a.type or "", render.agent_figures(a):gsub(" tokens", ""),
        a.done and "done" or (a.now or "") }), " · ")
      entry(a.done and "✓" or "⠿", a.done and "HellionToolDone" or "HellionShell", a.description or "", facts, a)
    end
    if #shells > 0 then
      add("")
      add("Shells", { { 0, 6, "HellionHeading" } })
    end
    for _, sh in ipairs(shells) do
      local title = (sh.description and sh.description ~= "") and sh.description or ((sh.command or ""):match("[^\n]*") or "")
      local facts
      if sh.done then
        facts = table.concat(vim.tbl_filter(function(x) return x ~= "" end, { sh.exit or "",
          sh.start and sh["end"] and clock(sh["end"] - sh.start) or "" }), " · ")
      else
        facts = table.concat(vim.tbl_filter(function(x) return x ~= "" end, {
          sh.start and clock(now - sh.start) or "", sh.now or "" }), " · ")
      end
      local bad = sh.done and sh.status ~= "completed"
      entry(sh.done and (bad and "✗" or "✓") or "⠿", bad and "HellionToolError" or sh.done and "HellionToolDone" or "HellionShell",
        title, facts, sh)
    end
    add("")
    if T.help then
      for _, k in ipairs({ { "<CR>", "show it on the left" }, { "x", "stop this shell" },
          { "X", "stop all subagents" }, { "H", "show / hide the ended ones" }, { "r", "re-read" },
          { "-", "back here, from a task" }, { "<leader>at", "close the list" }, { "?", "hide the keys" } }) do
        local t = ("  %-11s %s"):format(k[1], k[2])
        add(t, { { 2, #t, "HellionDim" } })
      end
    else
      add("? keys", { { 0, 6, "HellionDim" } })
    end
    vim.bo[T.buf].modifiable = true
    api.nvim_buf_set_lines(T.buf, 0, -1, false, lines)
    vim.bo[T.buf].modifiable = false
    api.nvim_buf_clear_namespace(T.buf, T.ns, 0, -1)
    for l, list in pairs(hls) do
      for _, h in ipairs(list) do
        pcall(api.nvim_buf_set_extmark, T.buf, T.ns, l - 1, h[1], { end_col = h[2], hl_group = h[3] })
      end
    end
  end

  function T.refresh(done)
    if S.driver and S.driver.tasks then -- the agent reports them (ACP)
      S.tasks = S.driver.tasks(S)
      if S.view then
        for _, a in ipairs(S.view.it.kind == "shell" and S.tasks.shells or S.tasks.agents) do
          if a.id == S.view.it.id then S.view.it = a end
        end
      end
      T.draw()
      if done then done() end
      return
    end
  end

  function T.leave()
    if T.watch then T.watch:stop(); T.watch = nil end
    if not S.view then return end
    S.view = nil
    S.items, S.last_rows = S.saved.items, {}
  end

  function S.show_session()
    if not S.view then return api.nvim_set_current_win(S.win) end
    T.leave()
    local s0 = S.saved
    S.saved = nil
    S.following = s0.following
    api.nvim_set_current_win(S.win)
    S.redraw(not s0.following and { focus = s0.key, shift = s0.shift } or { to_end = true })
    T.draw()
    S.load()
  end

  function T.stop(sh)
    if sh and sh.kind and S.driver and S.driver.stop_task then return S.driver.stop_task(S, sh) end
    vim.notify("This agent cannot stop it from here", vim.log.levels.WARN)
  end

  function T.stop_agents()
    if S.driver and S.driver.stop_agents then
      return S.driver.stop_agents(S)
    end
  end

  function T.find(id)
    for _, x in ipairs(S.tasks.agents or {}) do if x.id == id then return x end end
    for _, x in ipairs(S.tasks.shells or {}) do if x.id == id then return x end end
  end

  function S.open_agent(id, retried)
    local a = T.find(id)
    if not a then
      if retried then return vim.notify("Nothing to show for that task", vim.log.levels.WARN) end
      return T.refresh(function() S.open_agent(id, true) end)
    end
    if not S.view then
      local lnum = api.nvim_win_get_cursor(S.win)[1]
      local m = S.marks[lnum]
      S.saved = { items = S.items, following = S.following, key = m and m.key,
        shift = lnum - api.nvim_win_call(S.win, vim.fn.winsaveview).topline }
    end
    if T.watch then T.watch:stop(); T.watch = nil end
    S.view, S.items, S.last_rows = { it = a }, {}, {}
    api.nvim_set_current_win(S.win)
    local shell = a.kind == "shell"
    S.following = shell
    S.redraw({ stay = true })
    if not shell then api.nvim_win_set_cursor(S.win, { 1, 0 }) end
    T.draw()
    S.load(shell and { to_end = true } or { stay = true })
    if not a.file then return end -- (the agent tells what changes: no file to watch)
    T.watch = vim.uv.new_fs_event()
    local t = vim.uv.new_timer()
    T.watch:start(a.file, {}, function()
      t:stop()
      t:start(150, 0, vim.schedule_wrap(function()
        if S.view and S.view.it.id == id then S.load(); T.refresh(function() S.redraw() end) end
      end))
    end)
  end

  function S.open_tasks()
    if not (T.buf and api.nvim_buf_is_valid(T.buf)) then
      T.buf = api.nvim_create_buf(false, true)
      vim.bo[T.buf].bufhidden = "hide"
      vim.bo[T.buf].filetype = "claudetasks"
      api.nvim_buf_set_name(T.buf, "Hellion tasks")
      vim.bo[T.buf].modifiable = false
      local function tmap(lhs, rhs, desc)
        vim.keymap.set("n", lhs, rhs, { buffer = T.buf, nowait = true, desc = desc })
      end
      tmap("<CR>", function()
        local a = T.lines[api.nvim_win_get_cursor(0)[1]]
        if a == T.SESSION then S.show_session() elseif a then S.open_agent(a.id) end
      end, "Show it in the viewer's window")
      tmap("<leader>at", function() api.nvim_win_close(0, true) end, "Close the list")
      tmap("x", function() T.stop(T.lines[api.nvim_win_get_cursor(0)[1]]) end, "Stop this shell")
      tmap("X", T.stop_agents, "Stop all subagents")
      tmap("H", function() T.all = not T.all; T.draw() end, "Show / hide the ones that ended")
      tmap("?", function() T.help = not T.help; T.draw() end, "Show / hide the keys")
      tmap("r", function() T.refresh() end, "Re-read")
    end
    if not T.open() then
      local cols = api.nvim_win_get_width(S.win)
      T.win = api.nvim_open_win(T.buf, true, { split = "right", win = S.win,
        width = math.max(36, math.min(56, math.floor(cols / 4))) })
      local wo = vim.wo[T.win]
      wo.number, wo.relativenumber, wo.signcolumn, wo.foldcolumn = false, false, "no", "0"
      wo.wrap, wo.spell, wo.list, wo.cursorline, wo.winfixwidth = false, false, false, true, true
      wo.fillchars = "stl:─,stlnc:─,eob: "
      wo.winhighlight = "StatusLine:HellionRule,StatusLineNC:HellionRule"
      wo.statusline = "%#HellionRule#── %#HellionDim#tasks %#HellionRule#%="
    end
    api.nvim_set_current_win(T.win)
    T.draw()
    T.refresh(function()
      if not T.open() then return end
      local shown = S.view and S.view.it.id or "session"
      for l = 1, api.nvim_buf_line_count(T.buf) do
        if T.lines[l] and T.lines[l].id == shown then
          api.nvim_win_set_cursor(T.win, { l, 0 }); break
        end
      end
    end)
  end

  function T.count()
    if S.driver and S.driver.tasks then
      local was = T.agents_n + T.shells_n
      local tasks = S.driver.tasks(S)
      T.agents_n, T.shells_n = 0, 0
      for _, a in ipairs(tasks.agents) do if not a.done then T.agents_n = T.agents_n + 1 end end
      for _, sh in ipairs(tasks.shells) do if not sh.done then T.shells_n = T.shells_n + 1 end end
      if T.agents_n + T.shells_n > 0 or was > 0 then
        if S.view and S.view.it.kind == "shell" then S.load() end
        if T.open() then T.refresh() end
      end
    end
  end

  function T.badge()
    if T.agents_n + T.shells_n == 0 then return "" end
    local parts = {}
    if T.agents_n > 0 then parts[#parts + 1] = T.agents_n .. " agent" .. (T.agents_n == 1 and "" or "s") end
    if T.shells_n > 0 then parts[#parts + 1] = T.shells_n .. " shell" .. (T.shells_n == 1 and "" or "s") end
    return ("%%#HellionShell# %s %s %%#HellionDim#<leader>at "):format(
      S.spinner[math.floor(vim.uv.now() / 100) % #S.spinner + 1], table.concat(parts, " · "))
  end
end

return M

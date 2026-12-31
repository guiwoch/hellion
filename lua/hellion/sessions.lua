-- Full-screen Hellion session launcher & resumer (Claude + agy + codex).
-- ★ Pinned, then the folder Hellion was started in (Here), then everywhere
-- else, each by age, with Parked hidden behind H; sessions open elsewhere (an integration says which: herdr's other tabs),
-- inline choices (no floating popups, no q).
local api = vim.api
local md = require("hellion.markdown")
local events = require("hellion.events")
local accounts = require("hellion.accounts")
local width = md.width

local NULL_IS_NIL = { luanil = { object = true, array = true } }
local M = {}

local function short_path(p)
  if not p or p == "" then return "~" end
  local home = vim.env.HOME
  if home and p == home then return "~" end
  if home and p:sub(1, #home + 1) == home .. "/" then return "~/" .. p:sub(#home + 2) end
  return p
end

local function rel_age(mtime)
  if not mtime or mtime <= 0 then return "" end
  local d = math.max(0, os.time() - mtime)
  if d < 60 then return "just now" end
  if d < 3600 then return math.floor(d / 60) .. "m ago" end
  if d < 86400 then return math.floor(d / 3600) .. "h ago" end
  if d < 172800 then return "yesterday" end
  if d < 604800 then return math.floor(d / 86400) .. "d ago" end
  return os.date("%b %d", mtime)
end

local function size_text(n)
  if not n or n <= 0 then return "" end
  if n < 1024 * 1024 then return math.max(1, math.floor(n / 1024 + 0.5)) .. " KB" end
  return ("%.1f MB"):format(n / 1024 / 1024)
end

local function matches_filter(s, q)
  if not q or q == "" then return true end
  local low = q:lower()
  local hay = table.concat({
    s.alias or "", s.title or "", s.preview or "", s.branch or "", s.provider or "", s.cwd or "", s.id or "",
  }, " "):lower()
  for word in low:gmatch("%S+") do
    if not hay:find(word, 1, true) then return false end
  end
  return true
end

function M.open(opts)
  opts = opts or {}
  md.highlights()
  local root = opts.root or vim.env.HELLION_ROOT or vim.fn.getcwd()
  local py = root .. "/sessions.py"
  -- absolute, no slash at the end
  local default_cwd = opts.cwd or vim.env.HELLION_CWD or vim.fn.getcwd()
  default_cwd = vim.fn.fnamemodify(default_cwd, ":p"):gsub("(.)/+$", "%1")
  local current_sid = opts.current_sid
  local on_open = opts.on_open
  local on_close = opts.on_close

  local win = opts.win and api.nvim_win_is_valid(opts.win) and opts.win or api.nvim_get_current_win()
  local prev_buf = api.nvim_win_get_buf(win)
  local buf = api.nvim_create_buf(false, true)
  api.nvim_win_set_buf(win, buf)
  if opts.standalone and api.nvim_buf_is_valid(prev_buf) and prev_buf ~= buf then
    pcall(api.nvim_buf_delete, prev_buf, { force = true })
  end

  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].filetype = "hellionsessions"
  pcall(api.nvim_buf_set_name, buf, "Hellion sessions")
  vim.bo[buf].modifiable = false
  vim.b[buf].snacks_scope = false
  vim.b[buf].snacks_indent = false

  -- local to this buffer in the window: the buffer shown here after the
  -- launcher (the transcript) keeps the user's own window options
  local wo = vim.wo[win][0]
  wo.number, wo.relativenumber, wo.signcolumn, wo.foldcolumn = false, false, "no", "0"
  wo.wrap, wo.spell, wo.list, wo.cursorline = false, false, false, true
  wo.fillchars = "stl:─,stlnc:─,eob: "
  wo.winhighlight = "StatusLine:HellionRule,StatusLineNC:HellionRule"

  local ns = api.nvim_create_namespace("hellion_sessions")
  local ST = {
    buf = buf,
    win = win,
    sessions = {},
    filter = "",
    show_parked = false,
    show_help = false,
    loading = true,
    agy_loading = false,
    lines_map = {}, -- lnum -> { kind = "new"|"session"|"choice", ... }
    prompt = nil,   -- inline choice under a row: { target, sel, options = { { label, fn } } }
  }

  local function close_view()
    if on_close then
      if api.nvim_win_is_valid(win) and api.nvim_buf_is_valid(prev_buf) then
        api.nvim_win_set_buf(win, prev_buf)
      end
      on_close()
    end
  end

  local function cut(t, room)
    if width(t) > room then return vim.fn.strcharpart(t, 0, math.max(1, room - 1)) .. "…" end
    return t
  end

  -- Here: the folder and all under it. Of the home folder only the folder
  -- itself, or it would be everything. The agents record real paths.
  local here_dirs = { default_cwd, vim.uv.fs_realpath(default_cwd) }
  local here_deep = default_cwd ~= vim.env.HOME and default_cwd ~= "/"
  local function under(cwd) -- the path below Here ("": Here itself), or nil
    for _, d in ipairs(here_dirs) do
      if cwd == d then return "" end
      if here_deep and vim.startswith(cwd or "", d .. "/") then return cwd:sub(#d + 2) end
    end
  end
  local function is_here(cwd) return under(cwd) ~= nil end
  -- a row says its folder where the section doesn't
  local function folder_text(cwd)
    local sub = under(cwd)
    if sub == "" then return "" end
    return sub and "./" .. sub or short_path(cwd)
  end

  local function draw()
    if not api.nvim_buf_is_valid(buf) then return end
    local cols = api.nvim_win_is_valid(win) and api.nvim_win_get_width(win) or 100
    local w = math.max(40, math.min(108, cols - 4))
    local lines, hls = {}, {}
    local cur_l = api.nvim_win_is_valid(win) and api.nvim_win_get_cursor(win)[1] or 1
    local cur_m = ST.lines_map[cur_l]
    ST.lines_map = {}

    local function add(text, h, meta)
      lines[#lines + 1] = text
      hls[#lines] = h or {}
      ST.lines_map[#lines] = meta
    end

    local function draw_inline_prompt(key)
      local pr = ST.prompt
      if not (pr and pr.key == key) then return end
      if pr.warning then
        local wt = "      " .. cut(pr.warning, w - 6)
        add(wt, { { 6, #wt, pr.warn_hl or "HellionWarn" } }, { kind = "prompt_info" })
      end
      for i, opt in ipairs(pr.options) do
        local on = i == (pr.sel or 1)
        local mark = on and "❯ " or "  "
        local num = tostring(i) .. ". "
        local t = "      " .. mark .. num .. opt.label
        local hl = on and { { 6, #t, "HellionPick" } }
          or { { 6 + #mark, 6 + #mark + #num, "HellionDim" }, { 6 + #mark + #num, #t, "HellionText" } }
        add(t, hl, { kind = "choice", i = i, opt = opt, sel = on })
      end
      add("", {}, nil)
    end

    -- Statusline
    if api.nvim_win_is_valid(win) then
      local bits = { "%#HellionRule#── %#HellionHeading#Hellion sessions" }
      if ST.filter ~= "" then bits[#bits + 1] = "%#HellionDim# · /" .. ST.filter:gsub("%%", "%%%%") end
      if ST.show_parked then bits[#bits + 1] = "%#HellionDim# · parked" end
      if ST.agy_loading then bits[#bits + 1] = "%#HellionDim# · loading agy…" end
      bits[#bits + 1] = " %#HellionRule#%=%#HellionDim#" .. tostring(#ST.sessions) .. " sessions · ? keys %#HellionRule#──"
      vim.wo[win].statusline = table.concat(bits, "")
    end

    add("")
    -- Quick "New session" row
    local new_t = "  + New session   claude · agy · codex"
    add(new_t, { { 2, 15, "HellionToolName" }, { 18, #new_t, "HellionDim" } }, { kind = "new" })
    draw_inline_prompt("new")

    if ST.loading and #ST.sessions == 0 then
      add("")
      add("  loading sessions…", { { 2, 19, "HellionDim" } })
    else
      local pinned, near, far, parked = {}, {}, {}, {}
      for _, s in ipairs(ST.sessions) do
        if matches_filter(s, ST.filter) then
          local list = s.parked and parked or s.pinned and pinned or is_here(s.cwd) and near or far
          list[#list + 1] = s
        end
      end

      local function draw_session(s)
        local is_cur = current_sid and s.id == current_sid
        local live = ST.live and ST.live[s.id]
        local is_live = live and not is_cur
        local mark = is_cur and "▸ " or "  "
        local icon, icon_hl
        if s.pinned then icon, icon_hl = "★", "HellionHeading"
        elseif is_live then icon, icon_hl = "●", "HellionToolDone"
        elseif s.parked then icon, icon_hl = "◌", "HellionDim"
        else icon, icon_hl = "○", "HellionDim" end

        local title = cut((s.alias and s.alias ~= "" and s.alias) or s.title or s.id, w - 6)
        local line1 = mark .. icon .. " " .. title
        local i0 = #mark + #icon + 1
        local h1 = {
          { 0, #mark, "HellionHeading" },
          { #mark, #mark + #icon, icon_hl },
          { i0, #line1, is_cur and "HellionBold" or (s.parked and "HellionDim" or "HellionText") },
        }
        add(line1, h1, { kind = "session", session = s, row = 1 })

        local meta_parts = { s.provider or "claude" }
        local function fact(t) if t and t ~= "" then meta_parts[#meta_parts + 1] = t end end
        fact(rel_age(s.mtime))
        fact(size_text(s.size))
        fact(folder_text(s.cwd))
        fact(s.branch)
        local facts = table.concat(meta_parts, " · ")
        local live_tag = is_live and (" · live (" .. (live.status or "open") .. ")") or ""
        -- the last thing you asked, where there is room for it
        local asked = s.preview and s.preview ~= "" and s.preview ~= s.title and (" · “" .. s.preview .. "”") or ""
        local line2 = "    " .. cut(facts .. live_tag .. asked, w - 4)
        local h2 = { { 4, #line2, "HellionDim" } }
        if is_live then
          local ls = 4 + #facts + #" · "
          h2[#h2 + 1] = { math.min(ls, #line2), math.min(4 + #facts + #live_tag, #line2), "HellionWarn" }
        end
        add(line2, h2, { kind = "session", session = s, row = 2 })
        draw_inline_prompt("session:" .. s.provider .. ":" .. s.id)
      end

      local function draw_section(header, list)
        if #list == 0 then return end
        add("")
        local hline = "  " .. header
        add(hline, { { 2, #hline, "HellionHeading" } })
        for _, s in ipairs(list) do draw_session(s) end
      end

      local with_parked = ST.show_parked or ST.filter ~= ""
      draw_section("★ Pinned", pinned)
      draw_section("Here · " .. short_path(default_cwd), near)
      draw_section("Everywhere else", far)
      if with_parked then draw_section("Parked", parked) end

      if #pinned + #near + #far + (with_parked and #parked or 0) == 0 then
        add("")
        add("  no matching sessions", { { 2, 22, "HellionDim" } })
      end
    end

    add("")
    if ST.show_help then
      for _, k in ipairs({
        { "<CR>", "open / resume session" },
        { "n", "new session in this folder (pick the agent)" },
        { "A", "open on another account" },
        { "s", "star / pin to top" },
        { "r", "rename session" },
        { "p", "park / unpark session" },
        { "H", "show / hide parked sessions" },
        { "/", "filter by title, last message, agent, folder, branch" },
        { "R", "refresh list" },
        { "<Esc>", "clear filter / cancel / back" },
        { "?", "hide keys" },
      }) do
        local t = ("  %-10s %s"):format(k[1], k[2])
        add(t, { { 2, #t, "HellionDim" } })
      end
    else
      add("  ? keys", { { 2, 8, "HellionDim" } })
    end

    vim.bo[buf].modifiable = true
    api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    vim.bo[buf].modifiable = false
    api.nvim_buf_clear_namespace(buf, ns, 0, -1)
    for l, list in pairs(hls) do
      local m = ST.lines_map[l]
      if m and m.kind == "choice" and m.sel then
        pcall(api.nvim_buf_set_extmark, buf, ns, l - 1, 0, { line_hl_group = "HellionPick", priority = 50 })
      end
      for _, h in ipairs(list) do
        if h[2] > h[1] then
          pcall(api.nvim_buf_set_extmark, buf, ns, l - 1, h[1], { end_col = h[2], hl_group = h[3], priority = 100 })
        end
      end
    end
    if api.nvim_win_is_valid(win) then
      -- on what it was on: rows move when a list arrives or changes
      local target_l = math.max(1, math.min(cur_l, #lines))
      for l = 1, #lines do
        local m = ST.lines_map[l]
        if cur_m and m and m.kind == cur_m.kind and ((m.kind == "session"
            and m.session.id == cur_m.session.id and m.session.provider == cur_m.session.provider and m.row == cur_m.row)
            or (m.kind == "choice" and m.sel)) then
          target_l = l
          break
        end
      end
      pcall(api.nvim_win_set_cursor, win, { target_l, 0 })
    end
  end

  local function focus_first_choice()
    if not api.nvim_win_is_valid(win) then return end
    local want = ST.prompt and ST.prompt.sel or 1
    for l, m in pairs(ST.lines_map) do
      if m and m.kind == "choice" and m.i == want then
        pcall(api.nvim_win_set_cursor, win, { l, 0 })
        return
      end
    end
  end

  local function focus_first(kind)
    for l = 1, api.nvim_buf_line_count(buf) do
      local m = ST.lines_map[l]
      if m and m.kind == kind then return pcall(api.nvim_win_set_cursor, win, { l, 0 }) end
    end
  end

  local function run_set(s, flags, after)
    local cmd = { "python3", py, "set", s.provider, s.id }
    for _, f in ipairs(flags) do cmd[#cmd + 1] = f end
    if s.cwd and s.cwd ~= "" then vim.list_extend(cmd, { "--cwd", s.cwd }) end
    if s.title and s.title ~= "" then vim.list_extend(cmd, { "--title", s.title }) end
    if s.mtime and s.mtime > 0 then vim.list_extend(cmd, { "--mtime", tostring(s.mtime) }) end
    vim.system(cmd, { text = true }, vim.schedule_wrap(function(res)
      if res.code ~= 0 then
        return vim.notify("Could not save session metadata: " .. (res.stderr or ""), vim.log.levels.WARN)
      end
      if after then after() end
      draw()
    end))
  end

  -- One choice per account of the provider (hellion.accounts), the current
  -- one selected; `pick(account)` goes on with it.
  local function account_options(provider, pick)
    local opts, sel = {}, 1
    for i, a in ipairs(accounts.list(provider)) do
      if a.current then sel = i end
      local desc = accounts.describe(a)
      opts[#opts + 1] = {
        label = ("%-10s %s%s"):format(a.name, desc, a.current and "  · current" or ""),
        fn = function() pick(a) end,
      }
    end
    return opts, sel
  end

  -- in the folder Hellion was started in: `hellion <dir>` for another
  local function launch_new(provider, account)
    ST.prompt = nil
    draw()
    if on_open then on_open({ mode = "new", provider = provider, cwd = default_cwd, account = account }) end
  end

  -- a provider with more than one account asks which, first
  local function new_on(provider)
    if #accounts.list(provider) < 2 then return launch_new(provider) end
    local options, sel = account_options(provider, function(a) launch_new(provider, a) end)
    ST.prompt = { key = "new", warning = "Account (" .. provider .. "):", warn_hl = "HellionDim", sel = sel, options = options }
    draw()
    focus_first_choice()
  end

  local function open_new_prompt()
    ST.prompt = {
      key = "new",
      sel = 1,
      options = {
        { label = "claude   (Claude Code via ACP)", fn = function() new_on("claude") end },
        { label = "agy      (Antigravity via ACP)", fn = function() new_on("agy") end },
        { label = "codex    (Codex via ACP)", fn = function() new_on("codex") end },
      },
    }
    draw()
    focus_first_choice()
  end

  local function do_resume(s, account)
    ST.prompt = nil
    if on_open then
      on_open({ mode = "resume", provider = s.provider, id = s.id, cwd = s.cwd, account = account })
    end
  end

  local function activate_session(s, account)
    local is_cur = current_sid and s.id == current_sid
    local live = ST.live and ST.live[s.id]
    if live and not is_cur then
      ST.prompt = {
        key = "session:" .. s.provider .. ":" .. s.id,
        warning = "This session is open " .. (live.where or "elsewhere") .. " (" .. (live.status or "live") .. "). Resuming here too may fork its history.",
        sel = 1,
        options = vim.list_extend(live.focus and { { label = "Focus it there", fn = function()
            ST.prompt = nil
            draw()
            live.focus()
          end } } or {}, {
          { label = "Resume here anyway", fn = function() do_resume(s, account) end },
          { label = "Cancel", fn = function() ST.prompt = nil; draw() end },
        }),
      }
      draw()
      focus_first_choice()
      return
    end
    do_resume(s, account)
  end

  local function refresh()
    ST.loading = true
    draw()
    -- which sessions are open elsewhere: an integration answers, each with
    -- {status, where, focus()}; none loaded, none are
    events.emit("live_sessions", vim.schedule_wrap(function(live)
      ST.live = live
      draw()
    end))
    vim.system({ "python3", py, "list" }, { text = true }, vim.schedule_wrap(function(res)
      ST.loading = false
      local ok, data = pcall(vim.json.decode, res.stdout or "", NULL_IS_NIL)
      if res.code == 0 and ok and type(data) == "table" then
        ST.sessions = data.sessions or {}
      end
      draw()
    end))

    -- Async agy session discovery (skipped if HELLION_NO_AGY=1)
    if vim.env.HELLION_NO_AGY ~= "1" then
      ST.agy_loading = true
      draw()
      vim.system({ "python3", py, "agy" }, { text = true }, vim.schedule_wrap(function(res)
        ST.agy_loading = false
        local ok, agy_list = pcall(vim.json.decode, res.stdout or "", NULL_IS_NIL)
        if res.code == 0 and ok and type(agy_list) == "table" and #agy_list > 0 then
          local by_key = {}
          for _, s in ipairs(ST.sessions) do by_key[s.provider .. ":" .. s.id] = s end
          for _, a in ipairs(agy_list) do
            local k = "agy:" .. a.id
            if by_key[k] then
              if a.title and a.title ~= "" then by_key[k].title = a.title end
              if a.cwd and a.cwd ~= "" then by_key[k].cwd = a.cwd end
              by_key[k].size = a.size
              if (a.mtime or 0) > (by_key[k].mtime or 0) then by_key[k].mtime = a.mtime end
            else
              a.pinned, a.parked, a.alias = false, false, ""
              ST.sessions[#ST.sessions + 1] = a
            end
          end
          table.sort(ST.sessions, function(x, y) return (x.mtime or 0) > (y.mtime or 0) end)
        end
        draw()
      end))
    end
  end

  local function here()
    if not api.nvim_win_is_valid(win) then return nil end
    return ST.lines_map[api.nvim_win_get_cursor(win)[1]]
  end

  api.nvim_create_autocmd("CursorMoved", {
    buffer = buf,
    callback = function()
      local pr = ST.prompt
      if not pr then return end
      local m = here()
      if m and m.kind == "choice" and m.i ~= pr.sel then
        pr.sel = m.i
        draw()
      end
    end,
  })

  local function map(lhs, rhs, desc)
    vim.keymap.set("n", lhs, rhs, { buffer = buf, nowait = true, desc = desc })
  end

  map("<CR>", function()
    local m = here()
    if not m then return end
    if m.kind == "choice" and m.opt and m.opt.fn then return m.opt.fn() end
    if m.kind == "new" then return open_new_prompt() end
    if m.kind == "session" and m.session then return activate_session(m.session) end
  end, "Open / resume session")

  for d = 1, 9 do
    map(tostring(d), function()
      local pr = ST.prompt
      if pr and pr.options and pr.options[d] and pr.options[d].fn then
        return pr.options[d].fn()
      end
      api.nvim_feedkeys(tostring(d), "n", false)
    end, "Pick choice " .. d)
  end

  map("n", open_new_prompt, "New session")
  map("A", function()
    local m = here()
    if not (m and m.kind == "session") then return end
    local s = m.session
    if #accounts.list(s.provider) < 2 then
      return vim.notify("Only one " .. (s.provider or "claude") .. " account found")
    end
    local options, sel = account_options(s.provider, function(a) activate_session(s, a) end)
    ST.prompt = { key = "session:" .. s.provider .. ":" .. s.id, warning = "Open on account:", warn_hl = "HellionDim", sel = sel, options = options }
    draw()
    focus_first_choice()
  end, "Open on another account")
  map("s", function()
    local m = here()
    if not (m and m.kind == "session") then return end
    local s = m.session
    s.pinned = not s.pinned
    if s.pinned then s.parked = false end
    run_set(s, { "--pin", s.pinned and "1" or "0" })
  end, "Star / pin session")

  map("p", function()
    local m = here()
    if not (m and m.kind == "session") then return end
    local s = m.session
    s.parked = not s.parked
    if s.parked then s.pinned = false end
    run_set(s, { "--park", s.parked and "1" or "0" })
  end, "Park / unpark session")

  map("r", function()
    local m = here()
    if not (m and m.kind == "session") then return end
    local s = m.session
    local cur = (s.alias and s.alias ~= "") and s.alias or (s.title or "")
    local alias = vim.fn.input("Rename (empty to reset): ", cur)
    s.alias = vim.trim(alias)
    run_set(s, { "--alias", s.alias })
  end, "Rename session")

  map("/", function()
    ST.prompt = nil
    ST.filter = vim.trim(vim.fn.input("Filter: ", ST.filter))
    draw()
    if ST.filter ~= "" then focus_first("session") end
  end, "Filter sessions")

  map("H", function() ST.show_parked = not ST.show_parked; draw() end, "Show / hide parked sessions")
  map("R", refresh, "Refresh sessions")
  map("?", function() ST.show_help = not ST.show_help; draw() end, "Show / hide keys")
  map("<Esc>", function()
    if ST.prompt then ST.prompt = nil; return draw() end
    if ST.filter ~= "" then ST.filter = ""; return draw() end
    close_view()
  end, "Cancel / clear filter / back")

  refresh()
  focus_first("new") -- (and it stays there while the lists load)
  return ST
end

return M

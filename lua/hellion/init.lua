-- Hellion session orchestrator: state, transcript window/buffer, keymaps,
-- reload loop, spinner, and :HellionReload (exit 75).
local api = vim.api
local md = require("hellion.markdown")
local render = require("hellion.render")
local anim = require("hellion.anim")
local tree = require("hellion.tree")
local tasks_mod = require("hellion.tasks")
local compose_mod = require("hellion.compose")
local replies_mod = require("hellion.replies")
local status_mod = require("hellion.status")
local peek_mod = require("hellion.peek")
local picker_mod = require("hellion.picker")

local M = {}

local function window_options(w)
  local wo = vim.wo[w]
  wo.wrap = true
  wo.linebreak = true
  wo.breakindent = true
  wo.spell = false
  wo.list = false
  wo.foldenable = false
  wo.conceallevel = 0
  wo.colorcolumn = ""
  wo.cursorline = true
  wo.fillchars = "stl:─,stlnc:─,eob: "
  wo.winhighlight = "StatusLine:HellionRule,StatusLineNC:HellionRule"
  wo.statusline = "%#HellionRule#──%="
end

function M.start(opts)
  opts = opts or {}
  vim.opt.clipboard = "unnamedplus"
  md.highlights()
  api.nvim_create_autocmd("ColorScheme", { callback = md.highlights })

  -- Transcript scratch buffer (replaces placeholder buffer).
  local win = api.nvim_get_current_win()
  local placeholder = api.nvim_get_current_buf()
  local buf = api.nvim_create_buf(false, true)
  api.nvim_win_set_buf(win, buf)
  -- (the launcher's buffer wipes itself once hidden: it may be gone already)
  if api.nvim_buf_is_valid(placeholder) then api.nvim_buf_delete(placeholder, { force = true }) end
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].filetype = "claudeview"
  api.nvim_buf_set_name(buf, "Hellion transcript")
  vim.bo[buf].modifiable = false
  vim.b[buf].snacks_scope = false
  vim.b[buf].snacks_indent = false
  window_options(win)

  api.nvim_create_autocmd({ "WinEnter", "WinLeave" }, { buffer = buf, callback = function(ev)
    vim.wo[win].cursorlineopt = ev.event == "WinEnter" and "both" or "number"
  end })

  local driver_mod = require("hellion.drivers.acp")

  local acp_cmd = nil
  if vim.env.HELLION_ACP_CMD and vim.env.HELLION_ACP_CMD ~= "" then
    acp_cmd = vim.split(vim.env.HELLION_ACP_CMD, "%s+", { trimempty = true })
  end

  local S = {
    root = opts.root,
    cwd = opts.cwd or vim.env.HELLION_CWD,
    acp_cmd = opts.acp_cmd or acp_cmd,
    acp_label = opts.acp_label or (vim.env.HELLION_ACP_LABEL ~= "" and vim.env.HELLION_ACP_LABEL or nil),
    win = win,
    buf = buf,
    ns = api.nvim_create_namespace("claude_view"),
    driver = driver_mod,
    items = {},
    cache = {},
    ASK = { picks = {}, epoch = 0 },
    open_tools = {},
    work_open = {},
    turn_closed = {},
    diagram_source = {},
    diagram_epoch = 0,
    open_quotes = {},
    quote_epoch = 0,
    placed = {},
    last_rows = {},
    marks = {},
    key_first = {},
    turns = {},
    cur_width = nil,
    live = nil,
    live_key = "",
    view = nil,
    saved = nil,
    following = true,
    last_line = 1,
    last_redraw = "",
  }

  function S.redraw(ropts)
    render.redraw(S, ropts)
    tree.sync_cursor(S, win)
  end
  function S.invalidate(full)
    S.cache = {}
    if full then S.last_rows = {} end
  end

  -- the real cursor comes back in other windows (see tree.sync_cursor)
  api.nvim_create_autocmd({ "WinEnter", "WinLeave" }, {
    callback = function() vim.schedule(function() tree.sync_cursor(S, win) end) end,
  })
  api.nvim_create_autocmd("CursorMoved", {
    buffer = buf,
    callback = function()
      local l = api.nvim_win_get_cursor(win)[1]
      if math.abs(l - S.last_line) > 200 and l < api.nvim_buf_line_count(buf) - 1 then
        render.log_jump(("cursor %d -> %d of %d; mode %s; win %s; last redraw: %s"):format(S.last_line, l,
          api.nvim_buf_line_count(buf), vim.fn.mode(), api.nvim_get_current_win() == win and "transcript" or "other",
          S.last_redraw))
      end
      S.last_line = l
      if tree.moved(S, l) then S.redraw({ stay = true }) end
      -- (the move to the end the viewer made itself is not yours: any other is,
      -- and leaving the last line stops following, even while text streams in)
      if l == S.jump_line then return end
      S.jump_line = nil
      S.following = l >= api.nvim_buf_line_count(buf)
    end,
  })

  -- Reading the session -------------------------------------------------------
  function S.load(lopts)
    if S.view and S.view.it.kind == "shell" then
      local ok, lines = pcall(vim.fn.readfile, S.view.it.file or "", "", -3000)
      S.view.body = ok and table.concat(lines, "\n"):gsub("%s+$", "") or ""
      return S.redraw(lopts)
    end
    if S.driver and S.driver.view_items then -- the agent streams it all (ACP): nothing to read
      if S.view then S.items = S.driver.view_items(S, S.view.it) end
      return S.redraw(lopts)
    end
  end

  local function refit()
    if api.nvim_win_is_valid(win) and api.nvim_win_get_buf(win) == buf and render.text_width(S) ~= S.cur_width then S.redraw() end
  end
  api.nvim_create_autocmd({ "WinResized", "VimResized" }, { callback = refit })
  -- The columns left of the text (line numbers, signs) also take from its
  -- width, and no event says when: the numbers widen as the history grows.
  -- Rows as wide as the window (your messages) would wrap, each with a blank
  -- row after it. So the width is compared after each draw of the screen.
  local refitting = false
  api.nvim_set_decoration_provider(api.nvim_create_namespace("hellion_refit"), {
    on_end = function()
      if refitting or not S.cur_width or not api.nvim_win_is_valid(win) or api.nvim_win_get_buf(win) ~= buf
        or render.text_width(S) == S.cur_width then return end
      refitting = true
      vim.schedule(function() refitting = false; refit() end)
    end,
  })

  -- Attach subsystems ---------------------------------------------------------
  tasks_mod.attach(S)
  compose_mod.attach(S)
  replies_mod.attach(S)
  -- what was in the compose box before a hot reload
  do
    local saved = vim.env.HELLION_RESUME and (vim.env.HELLION_RESUME .. ".compose")
    if saved and vim.uv.fs_stat(saved) and S.compose_restore then
      local ok, st = pcall(function() return vim.json.decode(table.concat(vim.fn.readfile(saved), "\n")) end)
      os.remove(saved)
      if ok and type(st) == "table" then vim.schedule(function() S.compose_restore(st) end) end
    end
  end
  status_mod.attach(S)
  peek_mod.attach(S)
  picker_mod.attach(S)
  require("hellion.events").emit("viewer", S) -- (integrations)
  if S.driver and S.driver.attach then S.driver.attach(S) end

  -- Transcript keymaps --------------------------------------------------------
  local function map(lhs, rhs, desc)
    vim.keymap.set("n", lhs, rhs, { buffer = buf, nowait = true, desc = desc })
  end
  local function here() return S.marks[api.nvim_win_get_cursor(win)[1]] end
  -- (folded, a work block still shows its latest narration and steps, so
  -- whether it is open is its state, not whether it has rows)
  local function work_is_open(g) return S.work_open[g] == true end

  local function toggle()
    local m = here()
    local f = tree.focus(S)
    if f then
      -- a level picked with h: fold that whole node, from wherever the cursor is
      m = S.marks[S.key_first[f.key]]
    elseif m and m.row and m.row.diagram then
      local h = m.row.diagram.hash
      S.diagram_source[h] = (not S.diagram_source[h]) or nil
      S.diagram_epoch = S.diagram_epoch + 1
      return S.redraw({ stay = true })
    elseif m and m.row and m.row.quote_key then
      local qk = m.row.quote_key
      local cur_n = 0
      for _, mk in ipairs(S.marks) do
        if mk and mk.row and mk.row.quote_key == qk then cur_n = cur_n + 1 end
      end
      cur_n = math.max(0, cur_n - 1)
      local next_open = not S.open_quotes[qk]
      S.open_quotes[qk] = next_open or nil
      S.quote_epoch = (S.quote_epoch or 0) + 1
      if next_open then
        anim.fold.start(S, qk, "open", cur_n, -1, { scope = "quote" })
      elseif cur_n > 0 then
        anim.fold.start(S, qk, "close", cur_n, 0, { scope = "quote" })
      else
        anim.fold.cancel(S, qk)
      end
      S.following = false
      return S.redraw({ stay = true })
    end
    if not m or not m.turn then return end
    local t = m.turn
    local kind = m.kind == "gap" and "text" or m.kind == "compact" and "tool" or m.kind
    local function set_turn(closed) S.turn_closed[t.id] = closed or nil; return t.id end
    local function set_work(key, open)
      S.work_open[key] = open
      -- only the history moves: it unrolls above the latest narration, or
      -- rolls back up into the header
      local n = S.work_hist_n and S.work_hist_n[key] or 0
      if open then anim.fold.start(S, key, "open", 0, -1, { scope = "work" })
      elseif n > 0 then anim.fold.start(S, key, "close", n, 0, { scope = "work" })
      else anim.fold.cancel(S, key) end
      return key
    end
    local function set_tool(open)
      local key = m.item.id
      S.open_tools[key] = open or nil
      anim.fold.toggle(S, key, open, { scope = "tool" })
      return key
    end
    local focus
    if kind == "tool" then focus = set_tool(not render.tool_is_open(S, m.item))
    elseif kind == "thought" then
      local key = m.item.id
      local next_open = not render.thought_is_open(S, m.item)
      S.open_tools[key] = next_open
      anim.fold.toggle(S, key, next_open, { is_thought = true, scope = "thought" })
      focus = key
    elseif kind == "work" or kind == "note"
        or (kind == "text" and m.parent and m.parent:sub(1, 5) == "work:") then
      local g = kind == "work" and m.key or m.parent
      focus = g and set_work(g, not work_is_open(g)) or set_turn(not S.turn_closed[t.id])
    else focus = set_turn(not S.turn_closed[t.id]) end
    if S.turn_closed[t.id] then focus = t.id end
    S.following = false
    S.redraw({ focus = focus })
  end

  local function fold_all(how)
    anim.fold.clear(S)
    local m = here()
    if how == "work" or how == "work_open" then
      -- every tool call section, the turns and answers left as they are
      for _, t in ipairs(S.turns) do
        for _, seg in ipairs(t.segs or {}) do
          if seg.kind == "work" then S.work_open[seg.key] = how == "work_open" end
        end
      end
      if how == "work" then S.open_tools = {} end
      local k = m and m.kind
      local g = k == "work" and m.key
        or (m and m.parent and m.parent:sub(1, 5) == "work:" and m.parent) or nil
      return S.redraw(g and { focus = g } or { stay = true })
    elseif how == "turns" then
      for _, t in ipairs(S.turns) do S.turn_closed[t.id] = true end
    elseif how == "open" then
      S.turn_closed = {}
      for _, t in ipairs(S.turns) do
        for _, seg in ipairs(t.segs or {}) do
          if seg.kind == "work" then S.work_open[seg.key] = true end
        end
      end
    else
      S.turn_closed, S.work_open, S.open_tools = {}, {}, {}
    end
    S.redraw({ focus = m and m.turn and m.turn.id })
  end

  local function jump(kind, back)
    local lnum = api.nvim_win_get_cursor(win)[1]
    local step = back and -1 or 1
    local i = lnum + step
    while S.marks[i] do
      local k = S.marks[i].kind
      if (k == kind or (kind == "user" and k == "queued")) and S.marks[i].off == 0 then
        api.nvim_win_set_cursor(win, { i, 0 })
        return
      end
      i = i + step
    end
  end

  local function yank_item()
    local m = here()
    if not m or not m.turn then return end
    local text, what
    if m.kind == "tool" then
      local parts = {}
      if m.item.input then parts[#parts + 1] = m.item.input.body end
      if m.item.output then parts[#parts + 1] = m.item.output.body end
      text, what = table.concat(parts, "\n\n"), m.item.name
    elseif m.kind == "thought" then
      text, what = m.item.text, "thought"
    elseif m.kind == "user" or m.kind == "note" or m.kind == "queued" then
      text, what = m.item.text, m.kind == "user" and "your message" or "note"
    else
      local parts = {}
      for _, it in ipairs(m.turn.body) do if it.kind == "text" then parts[#parts + 1] = it.text end end
      text, what = table.concat(parts, "\n\n"), "answer"
    end
    vim.fn.setreg("+", text)
    vim.notify(("Copied %s (%d lines)"):format(what, #vim.split(text, "\n")))
  end

  local contract = require("hellion.contract")
  local acts = S.driver_actions or {}
  map("x", contract.action(S, "rewind"), contract.desc(S, "rewind"))
  map("<CR>", function()
    local m = here()
    if m and m.row and m.row.panel and S.panel then
      return picker_mod.pick(S, m.row.panel.i and m.row.panel.i >= 1 and m.row.panel.i or nil)
    end
    if m and m.row and m.row.ask and S.ASK.click then return S.ASK.click(m.row.ask) end
    if m and m.row and m.row.rewind and acts.rewind_pick then return acts.rewind_pick(m.row.rewind) end
    do -- on an image: open it
      local cur = api.nvim_win_get_cursor(S.win)
      local item, k = render.image_at(S, cur[1], cur[2])
      if item then
        if item.images and item.images[k] then return S.peek_images(item.images, k) end
        return vim.notify("That image's file is not at hand (only images sent from here are kept)")
      end
    end
    local it = m and m.item
    if it and (it.agent or it.shell) and (m.kind == "tool" or m.kind == "task") then
      return S.open_agent(it.agent or it.shell)
    end
    toggle()
  end, "Fold / unfold here; on an agent: its transcript; on an image: open it")
  map("za", toggle, "Fold / unfold here")
  map("h", function()
    local cur = api.nvim_win_get_cursor(win)
    if tree.up(S, cur[1], cur[2]) then return S.redraw({ stay = true }) end
    vim.cmd("normal! " .. vim.v.count1 .. "h")
  end, "Left; at the start of a row: select the section it sits in (again: the one around that)")
  map("l", function()
    local back = tree.down(S, function(key)
      anim.fold.cancel(S, key)
      if key:sub(1, 5) == "work:" then
        S.work_open[key] = true
      else
        S.open_tools[key] = true
      end
    end)
    if back == false then return vim.cmd("normal! " .. vim.v.count1 .. "l") end
    S.redraw({ stay = true })
    if type(back) == "table" then
      local line = tree.find(S, back)
      if line then
        S.jump_line = nil
        api.nvim_win_set_cursor(win, { line, back.col })
      end
    end
  end, "Right; with a section selected: back in, then to where h was pressed")
  map("zm", function() fold_all("work") end, "Fold every tool call section (answers stay open)")
  map("zr", function() fold_all("work_open") end, "Unfold every tool call section")
  map("zM", function() fold_all("turns") end, "Fold every turn to its prompt")
  map("zR", function() fold_all("open") end, "Unfold every turn and its work")
  map("zX", function() fold_all("reset") end, "Back to the default folds")
  require("hellion.blank_rows").setup(buf)
  map("]]", function() jump("user") end, "Next message of yours")
  map("[[", function() jump("user", true) end, "Previous message of yours")
  map("]t", function() jump("tool") end, "Next tool call")
  map("[t", function() jump("tool", true) end, "Previous tool call")
  map("gy", yank_item, "Yank the item under the cursor")
  map("r", function()
    if S.driver and S.driver.refresh then S.driver.refresh(S) end
    S.load()
  end, "Re-read the session")
  map("-", function()
    if S.view then return S.open_tasks() end
    vim.cmd("normal! " .. vim.v.count1 .. "-")
  end, "In a subagent's transcript: to the tasks list")

  if S.compose_win then
    local to_compose = function()
      api.nvim_set_current_win(S.compose_win)
      vim.cmd("startinsert!")
    end
    map("i", to_compose, "Write to agent")
    map("a", to_compose, "Write to agent")
  end

  -- <leader>a* actions --------------------------------------------------------
  pcall(function()
    local wk = { { "<leader>a", group = "hellion", buffer = buf } }
    if S.compose_buf then wk[#wk + 1] = { "<leader>a", group = "hellion", buffer = S.compose_buf } end
    require("which-key").add(wk)
  end)
  -- the driver's actions come from the contract: every key is mapped, and one
  -- the driver lacks says why (its description says so too). Mapped again
  -- when the driver learns what it can do (S.refresh_keys).
  function S.refresh_keys()
    for _, b in ipairs({ buf, S.compose_buf }) do
      if b and api.nvim_buf_is_valid(b) then
        for _, f in ipairs(contract.FEATURES) do
          if f.kind == "action" and f.key and f.key:find("^<leader>a") then
            vim.keymap.set("n", f.key, contract.action(S, f.id), { buffer = b, desc = contract.desc(S, f.id) })
          end
        end
        if b == buf then vim.keymap.set("n", "x", contract.action(S, "rewind"), { buffer = b, desc = contract.desc(S, "rewind") }) end
      end
    end
  end
  S.refresh_keys()
  api.nvim_create_user_command("HellionFeatures", function() contract.show(S) end,
    { desc = "Every Hellion feature, and what this agent does with it" })
  vim.schedule(function() contract.check(S) end)
  for _, b in ipairs({ buf, S.compose_buf }) do
    if b then
      local function lmap(lhs, rhs, desc)
        if rhs then vim.keymap.set("n", "<leader>a" .. lhs, rhs, { buffer = b, desc = desc }) end
      end
      lmap("s", S.send, "Send")
      lmap("p", S.peek_here, "Peek: image or diagram here")
      lmap("t", function()
        if S.T.open() then api.nvim_win_close(S.T.win, true) else S.open_tasks() end
      end, "Tasks: the session and its subagents, on the right")
      if b == S.compose_buf and acts.space then
        vim.keymap.set("i", "<Space>", acts.space, { buffer = b, desc = "Space; held: dictate" })
      end
    end
  end

  -- Animations: modular 30 FPS truecolor engine (lua/hellion/anim/)
  anim.attach(S, opts.animations)
  if S.replies_attach_anim then S.replies_attach_anim() end

  -- Initial load & resume cursor after hot reload -----------------------------
  api.nvim_set_current_win(win)
  local resume = vim.env.HELLION_RESUME
  local start = { to_end = true }
  if resume and vim.uv.fs_stat(resume) then
    local key = vim.trim(table.concat(vim.fn.readfile(resume), "\n"))
    os.remove(resume)
    local k, shift = key:match("^(.-)\t(%-?%d+)$")
    if k then start = { focus = k, shift = tonumber(shift) }
    elseif key ~= "" and key ~= "end" then start = { focus = key } end
  end
  api.nvim_create_autocmd("User", { pattern = "VeryLazy", once = true,
    callback = function() vim.schedule(function() S.load(start) end) end })
  vim.defer_fn(function() if #S.items == 0 then S.load(start) end end, 1500)

  -- Reload (:HellionReload) ------------------------------------------------------
  if resume and opts.root then
    local function check_syntax()
      for _, f in ipairs(vim.fn.glob(opts.root .. "/lua/hellion/**/*.lua", false, true)) do
        local ok, err = loadfile(f)
        if not ok then return false, f .. ":\n" .. tostring(err) end
      end
      return true
    end
    local function restart(ropts)
      local new_session = type(ropts) == "boolean" and ropts or (type(ropts) == "table" and ropts.new_session)
      local next_account = type(ropts) == "table" and ropts.account or nil
      -- an in-process agent runs inside this nvim: restarting mid-turn would
      -- end its turn. What you are typing goes along (S.compose_state).
      if S.driver and S.driver.in_process and S.effective and S.effective() ~= "idle" then
        return vim.defer_fn(function() restart(ropts) end, 1000)
      end
      local ok, err = check_syntax()
      if not ok then
        return vim.notify("Viewer not reloaded, syntax error:\n" .. tostring(err), vim.log.levels.ERROR)
      end
      if not new_session then
        local lnum = api.nvim_win_get_cursor(win)[1]
        local m = S.marks[lnum]
        local latest = m and m.turn and m.turn == S.turns[#S.turns]
        local shift = lnum - api.nvim_win_call(win, vim.fn.winsaveview).topline
        vim.fn.writefile({ (S.following or not m or latest or S.view) and "end" or (m.key .. "\t" .. shift) }, resume)
      end
      if not new_session and S.compose_state then
        pcall(function() vim.fn.writefile({ vim.json.encode(S.compose_state()) }, resume .. ".compose") end)
      end
      if not new_session and S.driver and S.driver.settings_state then
        local st = S.driver.settings_state(S)
        if st then pcall(function() vim.fn.writefile({ vim.json.encode(st) }, resume .. ".settings") end) end
      end
      -- every restart carries the accounts along: one picked in the launcher
      -- or by /account is set only in this nvim, not in hellion.sh's shell
      vim.fn.writefile(require("hellion.accounts").env_lines(next_account), resume .. ".env")
      local sid = S.driver and S.driver.session_id and S.driver.session_id(S)
      vim.fn.writefile({ S.acp_label or "claude", S.cwd or vim.fn.getcwd(), sid or "" }, resume .. ".target")
      vim.cmd("cquit! 75")
    end
    S.reload = restart
    api.nvim_create_user_command("HellionReload", function() restart() end,
      { desc = "Reload Hellion in place on the current session" })
  end

  -- The config applies in place (hellion/config.lua); core code changes wait
  -- for :HellionReload, so work in progress never restarts a live session.
  require("hellion.config").on_change(function()
    if not api.nvim_win_is_valid(win) then return end
    S.invalidate(true)
    S.redraw({ stay = true })
  end)

  return S
end

return M

-- Inline transcript panel (Model, Effort, Mode, Settings, Usage, Sessions).
-- Rendered at the end of the transcript buffer in the same style as questions
-- and rewind choices — no floating modal popups.
local api = vim.api

local M = {}

function M.close(S)
  local p = S.panel
  if not p then return end
  S.panel = nil
  if p.on_close then p.on_close() end
  S.redraw()
end

function M.refresh(S)
  if not S.panel then return end
  S.panel.epoch = (S.panel.epoch or 0) + 1
  S.redraw({ stay = true })
end

function M.focus(S)
  local p = S.panel
  if not (p and api.nvim_win_is_valid(S.win)) then return end
  api.nvim_set_current_win(S.win)
  local target_i = p.kind == "pick" and (p.sel or 1) or 0
  local first_panel_line
  for ln = #S.marks, 1, -1 do
    local mk = S.marks[ln]
    if mk and mk.row and mk.row.panel then
      first_panel_line = ln
      if mk.row.panel.i == target_i then
        pcall(api.nvim_win_set_cursor, S.win, { ln, 0 })
        return
      end
    end
  end
  if first_panel_line then
    pcall(api.nvim_win_set_cursor, S.win, { first_panel_line, 0 })
  end
end

function M.pick(S, idx)
  local p = S.panel
  if not (p and p.kind == "pick") then return end
  idx = idx or p.sel or 1
  local chosen = p.items and p.items[idx]
  if not chosen then return end
  local on_pick = p.on_pick
  if not p.keep_open then
    S.panel = nil
    S.redraw()
  end
  if on_pick then on_pick(chosen.value, chosen) end
end

function M.open(S, opts)
  opts = opts or {}
  local kind = opts.kind or "pick"
  local items = opts.items or {}
  if #items == 0 then
    return vim.notify(opts.empty or "Nothing to show", vim.log.levels.INFO)
  end
  S.panel = {
    kind = kind,
    title = opts.title or "Pick",
    subtitle = opts.subtitle,
    items = items,
    sel = math.max(1, math.min(opts.initial or 1, #items)),
    extra = opts.extra,
    footer = opts.footer,
    keep_open = opts.keep_open,
    on_pick = opts.on_pick,
    on_left = opts.on_left,
    on_right = opts.on_right,
    on_close = opts.on_close,
    epoch = 1,
  }
  S.redraw({ to_end = true })
  vim.schedule(function() M.focus(S) end)
end

function M.attach(S)
  api.nvim_create_autocmd({ "CursorMoved", "WinEnter" }, {
    buffer = S.buf,
    callback = function()
      local p = S.panel
      if not (p and p.kind == "pick") then return end
      if api.nvim_get_current_win() ~= S.win then return end
      local mk = S.marks[api.nvim_win_get_cursor(S.win)[1]]
      local at = mk and mk.row and mk.row.panel
      if at and at.i and at.i >= 1 and at.i ~= p.sel then
        p.sel = at.i
        M.refresh(S)
      end
    end,
  })

  local function side(dir, fallback)
    return function()
      local p = S.panel
      local fn = p and (dir < 0 and p.on_left or p.on_right)
      if fn then return fn() end
      api.nvim_feedkeys(api.nvim_replace_termcodes(fallback, true, false, true), "n", false)
    end
  end
  vim.keymap.set("n", "<Left>", side(-1, "<Left>"), { buffer = S.buf, desc = "Panel: previous option" })
  vim.keymap.set("n", "<Right>", side(1, "<Right>"), { buffer = S.buf, desc = "Panel: next option" })
  vim.keymap.set("n", "h", side(-1, "h"), { buffer = S.buf, desc = "Panel: previous option" })
  vim.keymap.set("n", "l", side(1, "l"), { buffer = S.buf, desc = "Panel: next option" })
end

return M

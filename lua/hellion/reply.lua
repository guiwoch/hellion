-- Inline replies to passages in the transcript: passage marks (▎ + ↪N),
-- floating reply editor (q), compact box refs (↪N), passive sync, jump (gd),
-- delete (dd), peek (<leader>ap), and send-time blockquote expansion.
local draft = require("hellion.ui.draft")
local api = vim.api
local M = {
  name = "reply",
  keys = { q = "reply", dd = "reply_delete", gd = "reply_jump" },
  vkeys = { q = "reply_visual" },
  says = {
    reply = "Edit reply here, or reply to this line",
    reply_visual = "Reply to selected passage in place",
    reply_delete = "Delete inline reply here",
    reply_jump = "Jump to this passage's reply in box",
  },
}

-- pure helpers -------------------------------------------------------------------------

function M.truncate(s, max_w)
  s = (s or ""):gsub("%s+", " "):gsub("^%s+", ""):gsub("%s+$", "")
  if max_w <= 1 then return "" end
  if vim.fn.strdisplaywidth(s) <= max_w then return s end
  local out = ""
  for i = 1, vim.fn.strchars(s) do
    local ch = vim.fn.strcharpart(s, i - 1, 1)
    if vim.fn.strdisplaywidth(out .. ch) > max_w - 1 then break end
    out = out .. ch
  end
  return out .. "…"
end

local function first_nonempty(text)
  for _, line in ipairs(vim.split(text or "", "\n", { plain = true })) do
    if line:match("%S") then return line end
  end
  return text or ""
end

function M.quote_lines(text)
  local out = {}
  for _, line in ipairs(vim.split(text or "", "\n", { plain = true })) do
    out[#out + 1] = line == "" and ">" or ("> " .. line)
  end
  return out
end

function M.extract(raw, c1, c2, linewise)
  local pieces = {}
  for i, line in ipairs(raw or {}) do
    if linewise then pieces[#pieces + 1] = line
    elseif #raw == 1 then pieces[#pieces + 1] = line:sub(c1 + 1, c2)
    elseif i == 1 then pieces[#pieces + 1] = line:sub(c1 + 1)
    elseif i == #raw then pieces[#pieces + 1] = line:sub(1, c2)
    else pieces[#pieces + 1] = line end
  end
  while #pieces > 0 and not pieces[1]:match("%S") do table.remove(pieces, 1) end
  while #pieces > 0 and not pieces[#pieces]:match("%S") do table.remove(pieces) end
  local q = table.concat(pieces, "\n")
  return q:match("%S") and q or nil
end

function M.expand(lines, refs)
  local out, expanded = {}, false
  for i, line in ipairs(lines or {}) do
    local n = line:match("^↪(%d+)%s*$")
    local ref = n and refs and refs[tonumber(n)]
    if ref then
      expanded = true
      for _, ql in ipairs(M.quote_lines(ref.quote)) do out[#out + 1] = ql end
      if lines[i + 1] and lines[i + 1]:match("%S") then out[#out + 1] = "" end
    else
      out[#out + 1] = line
    end
  end
  return out, expanded
end

-- feature runtime (see app.lua) --------------------------------------------------------

local R = {}
R.__index = R

function M.new(app)
  local self = setmetatable({
    app = app,
    refs = {}, -- id -> { id, quote, start_id, start_i, start_col, end_id, end_i, end_col, linewise }
    active_id = nil,
    preview_ref = nil,
    renumbering = false,
    ns_box = api.nvim_create_namespace("hellion.reply.box"),
  }, R)
  local view, box = app.screen.talk.view, app.screen.box
  view:set_decorate(function(n, i, r, look) self:decorate(n, i, r, look) end)
  self.group = api.nvim_create_augroup("hellion.reply." .. box.buf, {})
  api.nvim_create_autocmd({ "TextChanged", "TextChangedI", "TextChangedP" }, {
    group = self.group, buffer = box.buf, callback = function() self:sync_box() end,
  })
  api.nvim_create_autocmd({ "CursorMoved", "CursorMovedI", "WinEnter" }, {
    group = self.group, buffer = box.buf, callback = function() self:on_box_cursor() end,
  })
  api.nvim_create_autocmd("WinLeave", {
    group = self.group, buffer = box.buf, callback = function()
      if self.active_id ~= nil then
        self.active_id = nil
        self:repaint()
        self:sync_box()
      end
    end,
  })
  vim.keymap.set("n", "gd", function() self:jump_history(false) end, { buffer = box.buf, nowait = true, desc = "Jump to quoted passage in history" })
  box.hooks[#box.hooks + 1] = {
    enter = function() return self:jump_history(true) end,
    save = function(d) self:draft_save(nil, d) end,
    restore = function(d) self:draft_restore(nil, d) end,
  }
  return self
end

function R:view() return self.app.screen.talk.view end
function R:doc() return self.app.screen.talk.doc end
function R:box() return self.app.screen.box end

function R:repaint()
  local v = self:view()
  if v and v:alive() then v.painter:again() end
end

function R:alloc_id()
  local n = 0
  for _ in pairs(self.refs) do n = n + 1 end
  return n + 1
end

function R:ref_span(ref)
  local doc, v = self:doc(), self:view()
  local n1, n2 = doc.content.nodes[ref.start_id], doc.content.nodes[ref.end_id]
  local l1, l2 = v:row_of(n1, ref.start_i), v:row_of(n2, ref.end_i)
  if not l1 or not l2 then return nil end
  if l1 > l2 then l1, l2 = l2, l1 end
  return l1, l2
end

function R:decorate(_, _, r, look)
  if not next(self.refs) and not self.preview_ref then return end
  local l = r + 1
  local hits, ends, rail_hl, rail_active = {}, {}, nil, false
  local function check(ref, preview)
    local l1, l2 = self:ref_span(ref)
    if not l1 or l < l1 or l > l2 then return end
    local active = (ref.id == self.active_id) or preview
    hits[#hits + 1] = { ref = ref, l1 = l1, l2 = l2, active = active }
    local hl_rail = active and "HellionReplyTagActive" or "HellionReplyTag"
    if active or not rail_hl then rail_hl, rail_active = hl_rail, active end
    if l == l2 then ends[#ends + 1] = { id = ref.id, hl = hl_rail } end
  end
  for _, ref in pairs(self.refs) do check(ref, false) end
  if self.preview_ref and not self.refs[self.preview_ref.id] then check(self.preview_ref, true) end
  if #hits == 0 then return end
  table.sort(hits, function(a, b)
    if a.active ~= b.active then return not a.active end
    return a.ref.id < b.ref.id
  end)
  local tints = vim.list_extend({}, look.tints or {})
  for _, h in ipairs(hits) do
    local ref = h.ref
    local c1 = (l == h.l1 and not ref.linewise) and math.min(ref.start_col or 0, look.len) or 0
    local c2 = (l == h.l2 and not ref.linewise) and math.min(ref.end_col or look.len, look.len) or look.len
    if ref.linewise and look.len == 0 then c2 = -1 end
    if c2 >= 0 and c2 < c1 then c2 = c1 end
    vim.list_extend(tints, { c1, c2, h.active and "HellionReplyMarkActive" or "HellionReplyMark" })
  end
  look.tints = tints
  local over = vim.list_extend({}, look.over or {})
  if rail_hl then vim.list_extend(over, { 0, "▎", rail_hl }) end
  if #ends > 0 then
    table.sort(ends, function(a, b) return a.id < b.id end)
    for _, e in ipairs(ends) do vim.list_extend(over, { -1, " ↪" .. e.id, e.hl }) end
  end
  look.over = over
  local _ = rail_active
end

-- box helpers --------------------------------------------------------------------------

function R:ref_id_on_line(line)
  local n = line and line:match("^↪(%d+)%s*$")
  local id = n and tonumber(n)
  return id and self.refs[id] and id or nil
end

function R:find_block_in_box(id)
  local buf = self:box().buf
  if not api.nvim_buf_is_valid(buf) then return nil end
  local lines = api.nvim_buf_get_lines(buf, 0, -1, false)
  for i, line in ipairs(lines) do
    local n = line:match("^↪(%d+)%s*$")
    if n and tonumber(n) == id then
      local e = i
      while e + 1 <= #lines and lines[e + 1]:match("%S") and not lines[e + 1]:match("^↪%d+%s*$") do e = e + 1 end
      return i, e
    end
  end
end

function R:block_body_lines(id)
  local s, e = self:find_block_in_box(id)
  if not s or e <= s then return {} end
  return api.nvim_buf_get_lines(self:box().buf, s, e, false)
end

function R:box_ref_at_row(row)
  local buf = self:box().buf
  if not api.nvim_buf_is_valid(buf) then return nil end
  local lines = api.nvim_buf_get_lines(buf, 0, -1, false)
  if not row or row < 1 or row > #lines or not lines[row]:match("%S") then return nil end
  for i = row, 1, -1 do
    if not lines[i]:match("%S") then return nil end
    local id = self:ref_id_on_line(lines[i])
    if id then return self.refs[id], i end
  end
end

function R:renumber()
  local buf = self:box().buf
  if self.renumbering or not api.nvim_buf_is_valid(buf) then return false end
  local lines = api.nvim_buf_get_lines(buf, 0, -1, false)
  local order = {}
  for i, line in ipairs(lines) do
    local n = line:match("^↪(%d+)%s*$")
    local id = n and tonumber(n)
    if id and self.refs[id] then order[#order + 1] = { row = i, old_id = id, ref = self.refs[id] } end
  end
  local changed = false
  for idx, entry in ipairs(order) do if entry.old_id ~= idx then changed = true break end end
  if not changed then return false end
  local new_refs, new_active = {}, nil
  self.renumbering = true
  for idx, entry in ipairs(order) do
    entry.ref.id = idx
    new_refs[idx] = entry.ref
    if self.active_id == entry.old_id then new_active = idx end
    if entry.old_id ~= idx then api.nvim_buf_set_lines(buf, entry.row - 1, entry.row, false, { "↪" .. idx }) end
  end
  self.refs, self.active_id, self.renumbering = new_refs, new_active, false
  return true
end

function R:sync_box()
  local box = self:box()
  local buf = box.buf
  if self.renumbering or not api.nvim_buf_is_valid(buf) then return end
  local lines = api.nvim_buf_get_lines(buf, 0, -1, false)
  local present = {}
  for i, line in ipairs(lines) do
    local n = line:match("^↪(%d+)%s*$")
    if n then present[tonumber(n)] = i end
  end
  local removed = false
  for id in pairs(self.refs) do
    if not present[id] then
      self.refs[id] = nil
      if self.active_id == id then self.active_id = nil end
      removed = true
    end
  end
  local renumbered = self:renumber()
  if renumbered then lines = api.nvim_buf_get_lines(buf, 0, -1, false) end
  api.nvim_buf_clear_namespace(buf, self.ns_box, 0, -1)
  local win_w = api.nvim_win_is_valid(box.win) and api.nvim_win_get_width(box.win) or 80
  local max_w = math.max(16, win_w - 6)
  for i, line in ipairs(lines) do
    local id = self:ref_id_on_line(line)
    if id then
      local ref = self.refs[id]
      local hl = (id == self.active_id) and "HellionReplyTagActive" or "HellionReplyTag"
      api.nvim_buf_set_extmark(buf, self.ns_box, i - 1, 0, { end_col = #line, hl_group = hl, priority = 115 })
      local preview = M.truncate(first_nonempty(ref.quote), max_w - vim.fn.strdisplaywidth(line) - 1)
      if preview ~= "" then
        api.nvim_buf_set_extmark(buf, self.ns_box, i - 1, 0, { virt_text = { { " " .. preview, "HellionDim" } }, virt_text_pos = "eol", priority = 115 })
      end
    end
  end
  if removed or renumbered then self:repaint() end
end

function R:upsert_box_block(ref, body)
  local box = self:box()
  local buf = box.buf
  local lines = api.nvim_buf_get_lines(buf, 0, -1, false)
  local s, e = self:find_block_in_box(ref.id)
  if s then
    api.nvim_buf_set_lines(buf, s, e, false, body)
  else
    local block = { "↪" .. ref.id }
    for _, l in ipairs(body) do block[#block + 1] = l end
    local is_empty = (#lines == 1 and lines[1] == "")
    if is_empty then
      api.nvim_buf_set_lines(buf, 0, -1, false, block)
    else
      local last = #lines
      while last > 0 and not lines[last]:match("%S") do last = last - 1 end
      local chunk = last > 0 and vim.list_extend({ "" }, block) or block
      api.nvim_buf_set_lines(buf, last, #lines, false, chunk)
    end
  end
  self:sync_box()
  box:fit()
  self.app:on("changed")
end

function R:delete_ref(id)
  local box = self:box()
  local buf = box.buf
  local s, e = self:find_block_in_box(id)
  if s then
    local lines = api.nvim_buf_get_lines(buf, 0, -1, false)
    local del_s, del_e = s, e
    if del_e < #lines and not lines[del_e + 1]:match("%S") then del_e = del_e + 1
    elseif del_s > 1 and not lines[del_s - 1]:match("%S") then del_s = del_s - 1 end
    api.nvim_buf_set_lines(buf, del_s - 1, del_e, false, {})
  end
  self.refs[id] = nil
  if self.active_id == id then self.active_id = nil end
  self:sync_box()
  self:repaint()
  box:fit()
  self.app:on("changed")
end

function R:ref_at_cursor(lnum, col)
  local best, best_lines, best_cols = nil, math.huge, math.huge
  for _, ref in pairs(self.refs) do
    local l1, l2 = self:ref_span(ref)
    if l1 and l2 and lnum >= l1 and lnum <= l2 then
      local hit = true
      if not ref.linewise then
        if lnum == l1 and col < (ref.start_col or 0) then hit = false end
        if lnum == l2 and col >= (ref.end_col or math.huge) then hit = false end
      end
      if hit then
        local span_l = l2 - l1
        local span_c = ref.linewise and math.huge or ((ref.end_col or 0) - (ref.start_col or 0))
        if span_l < best_lines or (span_l == best_lines and span_c < best_cols)
          or (span_l == best_lines and span_c == best_cols and (not best or ref.id > best.id)) then
          best, best_lines, best_cols = ref, span_l, span_c
        end
      end
    end
  end
  return best
end

-- floating reply editor ----------------------------------------------------------------

function R:open_float(ref, is_new)
  if self.float_finish then self.float_finish() end
  local l1, l2 = self:ref_span(ref)
  if not l1 then return end
  local win = self.app.screen.win
  local back_cursor = api.nvim_win_get_cursor(win)
  self.preview_ref = ref
  self:repaint()

  local win_w, win_h = api.nvim_win_get_width(win), api.nvim_win_get_height(win)
  local info = vim.fn.getwininfo(win)[1]
  local col = info and info.textoff or 2
  local width = math.min(math.max(24, win_w - col - 4), 80)
  local init_lines = is_new and { "" } or self:block_body_lines(ref.id)
  if #init_lines == 0 then init_lines = { "" } end
  local height = math.max(2, math.min(8, #init_lines))

  local sp = vim.fn.screenpos(win, l2, 1)
  local wpos = api.nvim_win_get_position(win)
  local rel_row = (sp.row > 0) and (sp.row - wpos[1]) or 1
  if rel_row + height + 2 > win_h then
    local sp1 = vim.fn.screenpos(win, l1, 1)
    local top_row = (sp1.row > 0) and (sp1.row - wpos[1] - 1) or 0
    rel_row = math.max(0, top_row - height - 2)
  end

  local fbuf = api.nvim_create_buf(false, true)
  vim.bo[fbuf].buftype, vim.bo[fbuf].bufhidden, vim.bo[fbuf].swapfile, vim.bo[fbuf].filetype = "nofile", "wipe", false, "markdown"
  api.nvim_buf_set_lines(fbuf, 0, -1, false, init_lines)

  local title = (" ↪%d %s "):format(ref.id, M.truncate(first_nonempty(ref.quote), width - 8))
  local fwin = api.nvim_open_win(fbuf, true, {
    relative = "win", win = win, row = rel_row, col = col, width = width, height = height,
    border = "rounded", title = title, title_pos = "left", style = "minimal",
  })
  vim.wo[fwin].wrap, vim.wo[fwin].linebreak = true, true
  vim.wo[fwin].winhighlight = "FloatBorder:HellionReplyTag,FloatTitle:HellionReplyTag"
  api.nvim_win_set_cursor(fwin, { #init_lines, #init_lines[#init_lines] })

  local function fit_float()
    if not api.nvim_win_is_valid(fwin) then return end
    local h = require("hellion.text_rows")(fwin)
    local want = math.max(2, math.min(8, h))
    if want ~= api.nvim_win_get_height(fwin) then api.nvim_win_set_height(fwin, want) end
    if h <= 8 then api.nvim_win_call(fwin, function() vim.fn.winrestview({ topline = 1, skipcol = 0 }) end) end
  end

  local done = false
  local function finish()
    if done then return end
    done = true
    self.float_finish = nil
    local lines = api.nvim_buf_is_valid(fbuf) and api.nvim_buf_get_lines(fbuf, 0, -1, false) or {}
    while #lines > 0 and not lines[1]:match("%S") do table.remove(lines, 1) end
    while #lines > 0 and not lines[#lines]:match("%S") do table.remove(lines) end
    if api.nvim_win_is_valid(fwin) then pcall(api.nvim_win_close, fwin, true) end
    self.preview_ref = nil
    vim.cmd("stopinsert")
    if api.nvim_win_is_valid(win) then
      api.nvim_set_current_win(win)
      pcall(api.nvim_win_set_cursor, win, back_cursor)
    end
    if #lines > 0 then
      self.refs[ref.id] = ref
      self:upsert_box_block(ref, lines)
      self:repaint()
    elseif not is_new then
      self:delete_ref(ref.id)
    else
      self:repaint()
    end
  end
  self.float_finish = finish

  api.nvim_create_autocmd({ "TextChanged", "TextChangedI", "CursorMoved", "CursorMovedI" }, { buffer = fbuf, callback = fit_float })
  api.nvim_create_autocmd("WinLeave", { buffer = fbuf, once = true, callback = finish })
  for _, spec in ipairs({ { "n", "<Esc>" }, { "n", "q" }, { "n", "<CR>" }, { { "n", "i" }, "<C-s>" }, { { "n", "i" }, "<C-CR>" } }) do
    vim.keymap.set(spec[1], spec[2], finish, { buffer = fbuf, nowait = true, desc = "Save and close reply" })
  end
  vim.cmd("startinsert!")
end

function R:make_ref(l1, c1, l2, c2, linewise)
  local v = self:view()
  local n1, i1 = v:at_row(l1 - 1)
  local n2, i2 = v:at_row(l2 - 1)
  if not (n1 and n2) or n1.id == "status" or n2.id == "status" or n1.id == "header" or n2.id == "header" then return nil end
  local raw = api.nvim_buf_get_lines(v.buf, l1 - 1, l2, false)
  local quote = M.extract(raw, c1, c2, linewise)
  if not quote then return nil end
  return {
    id = self:alloc_id(),
    quote = quote,
    start_id = n1.id, start_i = i1, start_col = linewise and 0 or c1,
    end_id = n2.id, end_i = i2, end_col = linewise and #(raw[#raw] or "") or c2,
    linewise = linewise,
  }
end

-- actions & hooks ----------------------------------------------------------------------

function R:reply_normal()
  local win = self.app.screen.win
  local cur = api.nvim_win_get_cursor(win)
  local existing = self:ref_at_cursor(cur[1], cur[2])
  if existing then return self:open_float(existing, false) end
  local ref = self:make_ref(cur[1], 0, cur[1], 0, true)
  if ref then self:open_float(ref, true) end
end

function R:reply_visual(e)
  local vis = e and e.visual
  if not vis then return self:reply_normal() end
  local l1, c1 = vis.p1[2], vis.p1[3] - 1
  local l2, c2 = vis.p2[2], vis.p2[3] - 1
  if l1 > l2 or (l1 == l2 and c1 > c2) then l1, c1, l2, c2 = l2, c2, l1, c1 end
  local linewise = (vis.mode == "V")
  if not linewise then
    local end_line = api.nvim_buf_get_lines(self:view().buf, l2 - 1, l2, false)[1] or ""
    if #end_line > 0 and c2 < #end_line then
      local ok, extra = pcall(vim.str_utf_end, end_line, c2 + 1)
      c2 = c2 + 1 + (ok and extra or 0)
    else c2 = #end_line end
  end
  api.nvim_feedkeys(api.nvim_replace_termcodes("<Esc>", true, false, true), "nx", false)
  local ref = self:make_ref(l1, c1, l2, c2, linewise)
  if ref then self:open_float(ref, true) end
end

function R:reply_delete()
  local cur = api.nvim_win_get_cursor(self.app.screen.win)
  local existing = self:ref_at_cursor(cur[1], cur[2])
  if existing then self:delete_ref(existing.id) end
end

function R:jump_box()
  local cur = api.nvim_win_get_cursor(self.app.screen.win)
  local ref = self:ref_at_cursor(cur[1], cur[2])
  if not ref then return false end
  local s, e = self:find_block_in_box(ref.id)
  if not s then return false end
  local box = self:box()
  api.nvim_set_current_win(box.win)
  api.nvim_win_set_cursor(box.win, { math.min(s + 1, e), 0 })
  return true
end

function R:jump_history(only_header)
  local box = self:box()
  if not api.nvim_win_is_valid(box.win) then return false end
  local row = api.nvim_win_get_cursor(box.win)[1]
  if only_header then
    local line = api.nvim_buf_get_lines(box.buf, row - 1, row, false)[1] or ""
    if not self:ref_id_on_line(line) then return false end
  end
  local ref = self:box_ref_at_row(row)
  if not ref then return false end
  local l1 = self:ref_span(ref)
  if not l1 then return false end
  vim.cmd("stopinsert")
  local win = self.app.screen.win
  api.nvim_set_current_win(win)
  api.nvim_win_set_cursor(win, { l1, ref.linewise and 0 or (ref.start_col or 0) })
  api.nvim_win_call(win, function() vim.cmd("normal! zz") end)
  return true
end

function R:box_enter() return self:jump_history(true) end

function R:peek()
  local box = self:box()
  if api.nvim_get_current_buf() ~= box.buf then return false end
  local row = api.nvim_win_get_cursor(box.win)[1]
  local ref = self:box_ref_at_row(row)
  if not ref then return false end
  local back = api.nvim_get_current_win()
  local q = vim.split(ref.quote, "\n", { plain = true })
  local max_w = 24
  for _, l in ipairs(q) do max_w = math.max(max_w, vim.fn.strdisplaywidth(l)) end
  local w = math.min(max_w + 2, math.floor(vim.o.columns * 0.8))
  local h = math.min(math.max(1, #q), math.floor(vim.o.lines * 0.6))
  local pbuf = api.nvim_create_buf(false, true)
  vim.bo[pbuf].buftype, vim.bo[pbuf].bufhidden, vim.bo[pbuf].swapfile = "nofile", "wipe", false
  api.nvim_buf_set_lines(pbuf, 0, -1, false, q)
  vim.bo[pbuf].modifiable = false
  local pwin = api.nvim_open_win(pbuf, true, {
    relative = "editor", row = math.max(1, math.floor((vim.o.lines - h) / 2) - 1), col = math.max(1, math.floor((vim.o.columns - w) / 2)),
    width = w, height = h, border = "rounded", title = (" ↪%d quote "):format(ref.id), title_pos = "center", style = "minimal",
  })
  vim.wo[pwin].wrap, vim.wo[pwin].linebreak = true, true
  local close = function()
    if api.nvim_win_is_valid(pwin) then pcall(api.nvim_win_close, pwin, true) end
    if api.nvim_win_is_valid(back) then pcall(api.nvim_set_current_win, back) end
  end
  vim.keymap.set("n", "q", close, { buffer = pbuf, nowait = true })
  vim.keymap.set("n", "<Esc>", close, { buffer = pbuf, nowait = true })
  return true
end

function R:on_box_cursor()
  local box = self:box()
  if api.nvim_get_current_win() ~= box.win then return end
  local row = api.nvim_win_get_cursor(box.win)[1]
  local ref = self:box_ref_at_row(row)
  local new_active = ref and ref.id or nil
  if new_active ~= self.active_id then
    self.active_id = new_active
    self:repaint()
    self:sync_box()
  end
  local win = self.app.screen.win
  if ref and api.nvim_win_is_valid(win) then
    local l1 = self:ref_span(ref)
    if l1 then
      api.nvim_win_call(win, function()
        local w0, w1 = vim.fn.line("w0"), vim.fn.line("w$")
        if l1 < w0 or l1 > w1 then
          local h = api.nvim_win_get_height(win)
          vim.fn.winrestview({ topline = math.max(1, l1 - math.floor(h / 2)) })
        end
      end)
    end
  end
end

function R:prepare_send(_, message)
  if not next(self.refs) then return end
  local expanded, did = M.expand(message.draft and message.draft.lines or vim.split(message.text, "\n", { plain = true }), self.refs)
  if not did then return end
  message.text = vim.trim(table.concat(expanded, "\n"))
  message.parts = draft.parts(expanded, {})
end

function R:draft_save(_, d)
  if not next(self.refs) then return end
  local out = {}
  for id, ref in pairs(self.refs) do out[tostring(id)] = ref end
  d.replies = { refs = out }
end

function R:draft_restore(_, d)
  self.refs, self.active_id, self.preview_ref = {}, nil, nil
  for k, ref in pairs(d and d.replies and d.replies.refs or {}) do
    local id = tonumber(k)
    if id and type(ref) == "table" then ref.id = id self.refs[id] = ref end
  end
  self:sync_box()
  self:repaint()
end

function R:switch()
  if self.float_finish then self.float_finish() end
  self.refs, self.active_id, self.preview_ref = {}, nil, nil
  if api.nvim_buf_is_valid(self:box().buf) then api.nvim_buf_clear_namespace(self:box().buf, self.ns_box, 0, -1) end
  self:repaint()
end

function R:close()
  if self.float_finish then self.float_finish() end
  if self.group then pcall(api.nvim_del_augroup_by_id, self.group) self.group = nil end
end

R.actions = {
  reply = function(self) self:reply_normal() end,
  reply_visual = function(self, _, _, e) self:reply_visual(e) end,
  reply_delete = function(self) self:reply_delete() end,
  reply_jump = function(self) return self:jump_box() end,
}

return M

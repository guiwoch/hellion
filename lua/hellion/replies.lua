-- Inline replies to passages in the transcript: full-span history marks (▌N),
-- in-place floating reply box (q), compact compose refs (↪N), passive sync,
-- jump, peek, and send-time blockquote expansion.
local api = vim.api
local anim_color = require("hellion.anim.color")

local M = {}

local function truncate(s, max_w)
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

local function quote_lines(text)
  local out = {}
  for _, line in ipairs(vim.split(text or "", "\n", { plain = true })) do
    out[#out + 1] = line == "" and ">" or ("> " .. line)
  end
  return out
end

function M.attach(S)
  if not S.compose_buf then return end

  local ns_hist = api.nvim_create_namespace("hellion_replies_hist")
  local ns_comp = api.nvim_create_namespace("hellion_replies_comp")

  local refs = {} -- id (number) -> { id, quote, start_key, start_off, start_col, end_key, end_off, end_col, linewise }
  local active_id = nil
  local preview_ref = nil -- unsaved ref currently being typed in the float
  local float_win, float_buf, float_finish
  local railed_lines = {}

  local renumbering = false
  local fades = {} -- ref table -> { from = 0..1, to = 0..1, start_ms = ms }

  local function fade_cfg()
    local cfg = S.anim and S.anim.cfg
    if not (cfg and cfg.enabled) then return nil end
    local ms = cfg.reply and cfg.reply.fade_ms or 0
    if ms <= 0 then return nil end
    return cfg, cfg.dur(ms)
  end

  local function fade_level(ref, target, now)
    local f = fades[ref]
    if not f then return target, false end
    local _, dur = fade_cfg()
    if not dur then
      fades[ref] = nil
      return target, false
    end
    local t = (now - f.start_ms) / math.max(1, dur)
    if t >= 1 then
      fades[ref] = nil
      return f.to, false
    end
    local e = anim_color.ease.out_cubic(t)
    return f.from + (f.to - f.from) * e, true
  end

  local function start_fade(ref, from_v, to_v)
    if not ref then return end
    local _, dur = fade_cfg()
    if not dur then
      fades[ref] = nil
      return
    end
    local now = vim.uv.now()
    local cur = from_v
    if cur == nil then
      cur = fade_level(ref, to_v == 1 and 0 or 1, now)
    end
    if math.abs(cur - to_v) < 0.01 then
      fades[ref] = nil
      return
    end
    fades[ref] = { from = cur, to = to_v, start_ms = now }
    if S.spin_draw then S.spin_draw() end
  end

  local function alloc_id()
    local n = 0
    for _ in pairs(refs) do n = n + 1 end
    return n + 1
  end

  local function set_rail(l, hl)
    local pid = S.pre_ids and S.pre_ids[l]
    local r = S.last_rows and S.last_rows[l]
    if not (pid and r and r.pre and #r.pre > 0) then return end
    if not hl then
      pcall(api.nvim_buf_set_extmark, S.buf, S.ns, l - 1, 0,
        { id = pid, virt_text = r.pre, virt_text_pos = "inline", right_gravity = false })
      railed_lines[l] = nil
      return
    end
    local first = r.pre[1][1] or ""
    if first == "" then return end
    local rest = vim.fn.strcharpart(first, 1)
    local virt = { { "▎", hl } }
    if rest ~= "" then virt[#virt + 1] = { rest, r.pre[1][2] } end
    for i = 2, #r.pre do virt[#virt + 1] = r.pre[i] end
    pcall(api.nvim_buf_set_extmark, S.buf, S.ns, l - 1, 0,
      { id = pid, virt_text = virt, virt_text_pos = "inline", right_gravity = false })
    railed_lines[l] = true
  end

  local function clear_rails()
    for l in pairs(railed_lines) do set_rail(l, nil) end
    railed_lines = {}
  end

  local function find_line(key, off)
    local base = key and S.key_first and S.key_first[key]
    if not base then return nil end
    local l = base
    local rem = off or 0
    if rem < 0 and S.marks[l - 1] and S.marks[l - 1].kind == "gap" then return l - 1 end
    while rem > 0 and S.marks[l + 1] and S.marks[l + 1].key == key do
      l, rem = l + 1, rem - 1
    end
    return l
  end

  local function ref_span(ref)
    local l1 = find_line(ref.start_key, ref.start_off)
    local l2 = find_line(ref.end_key, ref.end_off)
    if not l1 or not l2 then return nil end
    if l1 > l2 then l1, l2 = l2, l1 end
    return l1, l2
  end

  local function draw_history(now)
    if not (S.buf and api.nvim_buf_is_valid(S.buf)) then return false end
    api.nvim_buf_clear_namespace(S.buf, ns_hist, 0, -1)
    clear_rails()
    local total = api.nvim_buf_line_count(S.buf)
    if total == 0 then return false end

    local list = {}
    for _, ref in pairs(refs) do
      local l1, l2 = ref_span(ref)
      if l1 and l2 and l1 <= total then
        list[#list + 1] = { ref = ref, l1 = l1, l2 = math.min(l2, total) }
      end
    end
    if preview_ref and not refs[preview_ref.id] then
      local l1, l2 = ref_span(preview_ref)
      if l1 and l2 and l1 <= total then
        list[#list + 1] = { ref = preview_ref, l1 = l1, l2 = math.min(l2, total), preview = true }
      end
    end
    if #list == 0 then return false end

    table.sort(list, function(a, b)
      local aa = (a.ref.id == active_id or a.preview) and 1 or 0
      local ba = (b.ref.id == active_id or b.preview) and 1 or 0
      if aa ~= ba then return aa < ba end
      return a.ref.id < b.ref.id
    end)

    now = now or vim.uv.now()
    local still_active = false
    local by_end, rail_hl = {}, {}
    for _, entry in ipairs(list) do
      local ref, l1, l2 = entry.ref, entry.l1, entry.l2
      local is_active = (ref.id == active_id) or entry.preview
      local target = is_active and 1 or 0
      local lvl, anim_on = fade_level(ref, target, now)
      if anim_on then still_active = true end
      local hl_bg, hl_rail
      if anim_on and anim_color.R.reply_dim then
        hl_bg = anim_color.pick(anim_color.R.reply_dim, lvl) or (is_active and "HellionReplyMarkActive" or "HellionReplyMark")
        hl_rail = anim_color.pick(anim_color.R.reply_rail, lvl) or (is_active and "HellionReplyTagActive" or "HellionReplyTag")
      else
        hl_bg = is_active and "HellionReplyMarkActive" or "HellionReplyMark"
        hl_rail = is_active and "HellionReplyTagActive" or "HellionReplyTag"
      end
      local prio = (is_active or anim_on) and 125 or 120
      for l = l1, l2 do
        local text = api.nvim_buf_get_lines(S.buf, l - 1, l, false)[1] or ""
        local c1 = (l == l1 and not ref.linewise) and math.min(ref.start_col or 0, #text) or 0
        local c2 = (l == l2 and not ref.linewise) and math.min(ref.end_col or #text, #text) or #text
        if c2 < c1 then c2 = c1 end
        pcall(api.nvim_buf_set_extmark, S.buf, ns_hist, l - 1, c1, {
          end_col = c2,
          hl_group = hl_bg,
          hl_eol = ref.linewise and #text == 0,
          priority = prio,
        })
        if is_active or not rail_hl[l] then rail_hl[l] = hl_rail end
      end
      by_end[l2] = by_end[l2] or {}
      by_end[l2][#by_end[l2] + 1] = { ref = ref, hl = hl_rail }
    end

    for l, hl in pairs(rail_hl) do set_rail(l, hl) end

    for l2, entries in pairs(by_end) do
      table.sort(entries, function(a, b) return a.ref.id < b.ref.id end)
      local virt = {}
      for _, e in ipairs(entries) do
        virt[#virt + 1] = { " ↪" .. e.ref.id, e.hl }
      end
      pcall(api.nvim_buf_set_extmark, S.buf, ns_hist, l2 - 1, 0, {
        virt_text = virt,
        virt_text_pos = "eol",
        hl_mode = "combine",
        priority = 130,
      })
    end
    return still_active
  end
  S.replies_draw = draw_history

  function S.replies_attach_anim()
    if not (S.anim and S.anim.register) then return end
    S.anim.register("replies", {
      draw = function(_, _, now)
        if not next(fades) then return false end
        return draw_history(now)
      end,
      reset = function()
        fades = {}
      end,
    })
  end

  local function ref_id_on_line(line)
    local n = line and line:match("^↪(%d+)%s*$")
    if not n then return nil end
    local id = tonumber(n)
    return refs[id] and id or nil
  end

  local function find_block_in_compose(id)
    if not (S.compose_buf and api.nvim_buf_is_valid(S.compose_buf)) then return nil end
    local lines = api.nvim_buf_get_lines(S.compose_buf, 0, -1, false)
    for i, line in ipairs(lines) do
      local n = line:match("^↪(%d+)%s*$")
      if n and tonumber(n) == id then
        local e = i
        while e + 1 <= #lines and lines[e + 1]:match("%S") and not lines[e + 1]:match("^↪%d+%s*$") do
          e = e + 1
        end
        return i, e
      end
    end
    return nil
  end

  local function block_body_lines(id)
    local s, e = find_block_in_compose(id)
    if not s or e <= s then return {} end
    return api.nvim_buf_get_lines(S.compose_buf, s, e, false)
  end

  local function compose_ref_at_row(row)
    if not (S.compose_buf and api.nvim_buf_is_valid(S.compose_buf)) then return nil end
    local lines = api.nvim_buf_get_lines(S.compose_buf, 0, -1, false)
    if not row or row < 1 or row > #lines then return nil end
    if not lines[row]:match("%S") then return nil end
    for i = row, 1, -1 do
      if not lines[i]:match("%S") then return nil end
      local id = ref_id_on_line(lines[i])
      if id then return refs[id], i end
    end
    return nil
  end

  local function renumber()
    if renumbering or not (S.compose_buf and api.nvim_buf_is_valid(S.compose_buf)) then return false end
    local lines = api.nvim_buf_get_lines(S.compose_buf, 0, -1, false)
    local order = {}
    for i, line in ipairs(lines) do
      local n = line:match("^↪(%d+)%s*$")
      local id = n and tonumber(n)
      if id and refs[id] then
        order[#order + 1] = { row = i, old_id = id, ref = refs[id] }
      end
    end
    local changed = false
    for idx, entry in ipairs(order) do
      if entry.old_id ~= idx then changed = true; break end
    end
    if not changed then return false end

    local new_refs, new_active = {}, nil
    renumbering = true
    for idx, entry in ipairs(order) do
      entry.ref.id = idx
      new_refs[idx] = entry.ref
      if active_id == entry.old_id then new_active = idx end
      if entry.old_id ~= idx then
        api.nvim_buf_set_lines(S.compose_buf, entry.row - 1, entry.row, false, { "↪" .. idx })
      end
    end
    refs = new_refs
    active_id = new_active
    renumbering = false
    return true
  end

  local function sync_compose()
    if renumbering or not (S.compose_buf and api.nvim_buf_is_valid(S.compose_buf)) then return end
    local lines = api.nvim_buf_get_lines(S.compose_buf, 0, -1, false)
    local present = {}
    for i, line in ipairs(lines) do
      local n = line:match("^↪(%d+)%s*$")
      if n then present[tonumber(n)] = i end
    end
    local removed = false
    for id in pairs(refs) do
      if not present[id] then
        refs[id] = nil
        if active_id == id then active_id = nil end
        removed = true
      end
    end
    local renumbered = renumber()
    if renumbered then lines = api.nvim_buf_get_lines(S.compose_buf, 0, -1, false) end

    api.nvim_buf_clear_namespace(S.compose_buf, ns_comp, 0, -1)
    local win_w = (S.compose_win and api.nvim_win_is_valid(S.compose_win)) and api.nvim_win_get_width(S.compose_win) or 80
    local max_w = math.max(16, win_w - 6)
    for i, line in ipairs(lines) do
      local id = ref_id_on_line(line)
      if id then
        local ref = refs[id]
        local hl_tag = (id == active_id) and "HellionReplyTagActive" or "HellionReplyTag"
        api.nvim_buf_set_extmark(S.compose_buf, ns_comp, i - 1, 0, {
          end_col = #line,
          hl_group = hl_tag,
          priority = 115,
        })
        local preview = truncate(first_nonempty(ref.quote), max_w - vim.fn.strdisplaywidth(line) - 1)
        if preview ~= "" then
          api.nvim_buf_set_extmark(S.compose_buf, ns_comp, i - 1, 0, {
            virt_text = { { " " .. preview, "HellionDim" } },
            virt_text_pos = "eol",
            priority = 115,
          })
        end
      end
    end
    if removed or renumbered then draw_history() end
  end

  local function upsert_compose_block(ref, body)
    local lines = api.nvim_buf_get_lines(S.compose_buf, 0, -1, false)
    local s, e = find_block_in_compose(ref.id)
    if s then
      api.nvim_buf_set_lines(S.compose_buf, s, e, false, body)
    else
      local block = { "↪" .. ref.id }
      for _, l in ipairs(body) do block[#block + 1] = l end

      local is_empty = (#lines == 1 and lines[1] == "")
      if is_empty then
        api.nvim_buf_set_lines(S.compose_buf, 0, -1, false, block)
      else
        local last = #lines
        while last > 0 and not lines[last]:match("%S") do last = last - 1 end
        local chunk = last > 0 and vim.list_extend({ "" }, block) or block
        api.nvim_buf_set_lines(S.compose_buf, last, #lines, false, chunk)
      end
    end
    sync_compose()
    if S.fit_compose then S.fit_compose() end
  end

  local function delete_ref(id)
    local s, e = find_block_in_compose(id)
    if s then
      local lines = api.nvim_buf_get_lines(S.compose_buf, 0, -1, false)
      local del_s, del_e = s, e
      if del_e < #lines and not lines[del_e + 1]:match("%S") then
        del_e = del_e + 1
      elseif del_s > 1 and not lines[del_s - 1]:match("%S") then
        del_s = del_s - 1
      end
      api.nvim_buf_set_lines(S.compose_buf, del_s - 1, del_e, false, {})
    end
    refs[id] = nil
    if active_id == id then active_id = nil end
    sync_compose()
    draw_history()
    if S.fit_compose then S.fit_compose() end
  end

  local function ref_at_history_cursor(lnum, col)
    local best, best_lines, best_cols = nil, math.huge, math.huge
    for _, ref in pairs(refs) do
      local l1, l2 = ref_span(ref)
      if l1 and l2 and lnum >= l1 and lnum <= l2 then
        local hit = true
        if not ref.linewise then
          if lnum == l1 and col < (ref.start_col or 0) then hit = false end
          if lnum == l2 and col >= (ref.end_col or math.huge) then hit = false end
        end
        if hit then
          local span_l = l2 - l1
          local span_c = ref.linewise and math.huge or ((ref.end_col or 0) - (ref.start_col or 0))
          if span_l < best_lines
            or (span_l == best_lines and span_c < best_cols)
            or (span_l == best_lines and span_c == best_cols and (not best or ref.id > best.id))
          then
            best, best_lines, best_cols = ref, span_l, span_c
          end
        end
      end
    end
    return best
  end

  local function open_float(ref, is_new)
    if float_finish then float_finish() end
    local l1, l2 = ref_span(ref)
    if not l1 then return end

    local back_win = S.win
    local back_cursor = api.nvim_win_get_cursor(S.win)

    preview_ref = ref
    draw_history()

    local win_w = api.nvim_win_get_width(S.win)
    local win_h = api.nvim_win_get_height(S.win)
    local width = math.min(math.max(36, win_w - 8), 80)
    local init_lines = is_new and { "" } or block_body_lines(ref.id)
    if #init_lines == 0 then init_lines = { "" } end
    local height = math.max(2, math.min(8, #init_lines))

    local sp = vim.fn.screenpos(S.win, l2, 1)
    local wpos = api.nvim_win_get_position(S.win)
    local rel_row = (sp.row > 0) and (sp.row - wpos[1]) or 1
    if rel_row + height + 2 > win_h then
      local sp1 = vim.fn.screenpos(S.win, l1, 1)
      local top_row = (sp1.row > 0) and (sp1.row - wpos[1] - 1) or 0
      rel_row = math.max(0, top_row - height - 2)
    end

    local fbuf = api.nvim_create_buf(false, true)
    vim.bo[fbuf].buftype = "nofile"
    vim.bo[fbuf].bufhidden = "wipe"
    vim.bo[fbuf].swapfile = false
    vim.bo[fbuf].filetype = "markdown"
    api.nvim_buf_set_lines(fbuf, 0, -1, false, init_lines)

    local title = (" ↪%d %s "):format(ref.id, truncate(first_nonempty(ref.quote), width - 8))
    local fwin = api.nvim_open_win(fbuf, true, {
      relative = "win",
      win = S.win,
      row = rel_row,
      col = 2,
      width = width,
      height = height,
      border = "rounded",
      title = title,
      title_pos = "left",
      style = "minimal",
    })
    vim.wo[fwin].wrap = true
    vim.wo[fwin].linebreak = true
    vim.wo[fwin].winhighlight = "FloatBorder:HellionReplyTag,FloatTitle:HellionReplyTag"

    float_win, float_buf = fwin, fbuf
    api.nvim_win_set_cursor(fwin, { #init_lines, #init_lines[#init_lines] })

    local function fit_float()
      if not (float_win and api.nvim_win_is_valid(float_win)) then return end
      local h = require("hellion.text_rows")(float_win)
      local want = math.max(2, math.min(8, h))
      if want ~= api.nvim_win_get_height(float_win) then
        api.nvim_win_set_height(float_win, want)
      end
      if h <= 8 then
        api.nvim_win_call(float_win, function() vim.fn.winrestview({ topline = 1, skipcol = 0 }) end)
      end
    end

    local done = false
    local function finish()
      if done then return end
      done = true
      float_finish = nil

      local lines = api.nvim_buf_is_valid(fbuf) and api.nvim_buf_get_lines(fbuf, 0, -1, false) or {}
      while #lines > 0 and not lines[1]:match("%S") do table.remove(lines, 1) end
      while #lines > 0 and not lines[#lines]:match("%S") do table.remove(lines) end

      if api.nvim_win_is_valid(fwin) then pcall(api.nvim_win_close, fwin, true) end
      float_win, float_buf = nil, nil
      preview_ref = nil

      vim.cmd("stopinsert")
      if api.nvim_win_is_valid(back_win) then
        api.nvim_set_current_win(back_win)
        pcall(api.nvim_win_set_cursor, back_win, back_cursor)
      end

      if #lines > 0 then
        refs[ref.id] = ref
        upsert_compose_block(ref, lines)
        if is_new then start_fade(ref, 1, 0) end
        draw_history()
      else
        if not is_new then delete_ref(ref.id) else draw_history() end
      end
    end
    float_finish = finish

    api.nvim_create_autocmd({ "TextChanged", "TextChangedI", "CursorMoved", "CursorMovedI" },
      { buffer = fbuf, callback = fit_float })
    api.nvim_create_autocmd("WinLeave", { buffer = fbuf, once = true, callback = finish })

    local fmap = function(modes, lhs, desc)
      vim.keymap.set(modes, lhs, finish, { buffer = fbuf, nowait = true, desc = desc })
    end
    fmap("n", "<Esc>", "Save and close reply")
    fmap("n", "q", "Save and close reply")
    fmap("n", "<CR>", "Save and close reply")
    fmap({ "n", "i" }, "<C-s>", "Save and close reply")
    fmap({ "n", "i" }, "<C-CR>", "Save and close reply")

    vim.cmd("startinsert!")
  end

  local function make_ref_from_range(l1, c1, l2, c2, linewise)
    local m1, m2 = S.marks[l1], S.marks[l2]
    if not (m1 and m2 and m1.key and m2.key) then return nil end
    if m1.kind == "working" or m2.kind == "working" then return nil end

    local raw = api.nvim_buf_get_lines(S.buf, l1 - 1, l2, false)
    if #raw == 0 then return nil end
    local pieces = {}
    for i, line in ipairs(raw) do
      if linewise then
        pieces[#pieces + 1] = line
      elseif l1 == l2 then
        pieces[#pieces + 1] = line:sub(c1 + 1, c2)
      elseif i == 1 then
        pieces[#pieces + 1] = line:sub(c1 + 1)
      elseif i == #raw then
        pieces[#pieces + 1] = line:sub(1, c2)
      else
        pieces[#pieces + 1] = line
      end
    end
    while #pieces > 0 and not pieces[1]:match("%S") do table.remove(pieces, 1) end
    while #pieces > 0 and not pieces[#pieces]:match("%S") do table.remove(pieces) end
    local quote = table.concat(pieces, "\n")
    if not quote:match("%S") then return nil end

    return {
      id = alloc_id(),
      quote = quote,
      start_key = m1.key,
      start_off = m1.off or 0,
      start_col = linewise and 0 or c1,
      end_key = m2.key,
      end_off = m2.off or 0,
      end_col = linewise and #(raw[#raw] or "") or c2,
      linewise = linewise,
    }
  end

  -- Visual mode `q`: always create a new inline reply (intersections allowed).
  function S.reply_visual()
    local mode = vim.fn.mode()
    local p1 = vim.fn.getpos("v")
    local p2 = vim.fn.getpos(".")
    local l1, c1 = p1[2], p1[3] - 1
    local l2, c2 = p2[2], p2[3] - 1
    if l1 > l2 or (l1 == l2 and c1 > c2) then
      l1, c1, l2, c2 = l2, c2, l1, c1
    end
    local linewise = (mode == "V")
    if not linewise then
      local end_line = api.nvim_buf_get_lines(S.buf, l2 - 1, l2, false)[1] or ""
      if #end_line > 0 and c2 < #end_line then
        local ok, extra = pcall(vim.str_utf_end, end_line, c2 + 1)
        c2 = c2 + 1 + (ok and extra or 0)
      else
        c2 = #end_line
      end
    end
    -- Exit visual mode before opening the float.
    local esc = api.nvim_replace_termcodes("<Esc>", true, false, true)
    api.nvim_feedkeys(esc, "nx", false)

    local ref = make_ref_from_range(l1, c1, l2, c2, linewise)
    if not ref then return end
    open_float(ref, true)
  end

  -- Normal mode `q`: edit existing reply if over a marked section, else reply to current line.
  function S.reply_normal()
    local cur = api.nvim_win_get_cursor(S.win)
    local existing = ref_at_history_cursor(cur[1], cur[2])
    if existing then
      return open_float(existing, false)
    end
    local ref = make_ref_from_range(cur[1], 0, cur[1], 0, true)
    if not ref then return end
    open_float(ref, true)
  end

  -- Normal mode `dd` in history: delete the reply under cursor (history + compose).
  function S.reply_delete_here()
    local cur = api.nvim_win_get_cursor(S.win)
    local existing = ref_at_history_cursor(cur[1], cur[2])
    if existing then delete_ref(existing.id) end
  end

  -- Jump from compose -> history (true if jumped).
  function S.reply_jump_history(only_header)
    local row = api.nvim_win_get_cursor(S.compose_win)[1]
    if only_header then
      local line = api.nvim_buf_get_lines(S.compose_buf, row - 1, row, false)[1] or ""
      if not ref_id_on_line(line) then return false end
    end
    local ref = compose_ref_at_row(row)
    if not ref then return false end
    local l1 = ref_span(ref)
    if not l1 then return false end
    vim.cmd("stopinsert")
    api.nvim_set_current_win(S.win)
    S.following = false
    api.nvim_win_set_cursor(S.win, { l1, ref.linewise and 0 or (ref.start_col or 0) })
    api.nvim_win_call(S.win, function() vim.cmd("normal! zz") end)
    return true
  end

  -- Jump from history -> compose.
  function S.reply_jump_compose()
    local cur = api.nvim_win_get_cursor(S.win)
    local ref = ref_at_history_cursor(cur[1], cur[2])
    if not ref then return false end
    local s, e = find_block_in_compose(ref.id)
    if not s then return false end
    api.nvim_set_current_win(S.compose_win)
    api.nvim_win_set_cursor(S.compose_win, { math.min(s + 1, e), 0 })
    return true
  end

  -- Peek full quote in a float (<leader>ap from compose).
  function S.reply_peek()
    if not (S.compose_buf and api.nvim_get_current_buf() == S.compose_buf) then return false end
    local row = api.nvim_win_get_cursor(S.compose_win)[1]
    local ref = compose_ref_at_row(row)
    if not ref then return false end
    local back = api.nvim_get_current_win()
    local q = vim.split(ref.quote, "\n", { plain = true })
    local max_w = 24
    for _, l in ipairs(q) do max_w = math.max(max_w, vim.fn.strdisplaywidth(l)) end
    local w = math.min(max_w + 2, math.floor(vim.o.columns * 0.8))
    local h = math.min(math.max(1, #q), math.floor(vim.o.lines * 0.6))
    local pbuf = api.nvim_create_buf(false, true)
    vim.bo[pbuf].buftype = "nofile"
    vim.bo[pbuf].bufhidden = "wipe"
    vim.bo[pbuf].swapfile = false
    api.nvim_buf_set_lines(pbuf, 0, -1, false, q)
    vim.bo[pbuf].modifiable = false
    local pwin = api.nvim_open_win(pbuf, true, {
      relative = "editor",
      row = math.max(1, math.floor((vim.o.lines - h) / 2) - 1),
      col = math.max(1, math.floor((vim.o.columns - w) / 2)),
      width = w,
      height = h,
      border = "rounded",
      title = (" ↪%d quote "):format(ref.id),
      title_pos = "center",
      style = "minimal",
    })
    vim.wo[pwin].wrap = true
    vim.wo[pwin].linebreak = true
    local close = function()
      if api.nvim_win_is_valid(pwin) then pcall(api.nvim_win_close, pwin, true) end
      if api.nvim_win_is_valid(back) then pcall(api.nvim_set_current_win, back) end
    end
    vim.keymap.set("n", "q", close, { buffer = pbuf, nowait = true })
    vim.keymap.set("n", "<Esc>", close, { buffer = pbuf, nowait = true })
    return true
  end

  -- Expand ↪N lines into markdown blockquotes on send.
  function S.replies_expand(lines)
    local out = {}
    local expanded = false
    for i, line in ipairs(lines) do
      local id = ref_id_on_line(line)
      if id then
        expanded = true
        for _, ql in ipairs(quote_lines(refs[id].quote)) do out[#out + 1] = ql end
        if lines[i + 1] and lines[i + 1]:match("%S") then
          out[#out + 1] = ""
        end
      else
        out[#out + 1] = line
      end
    end
    return out, expanded
  end

  function S.replies_clear()
    refs = {}
    fades = {}
    active_id = nil
    preview_ref = nil
    clear_rails()
    if S.buf and api.nvim_buf_is_valid(S.buf) then api.nvim_buf_clear_namespace(S.buf, ns_hist, 0, -1) end
    if S.compose_buf and api.nvim_buf_is_valid(S.compose_buf) then api.nvim_buf_clear_namespace(S.compose_buf, ns_comp, 0, -1) end
  end

  function S.replies_state()
    local out = {}
    for id, ref in pairs(refs) do out[tostring(id)] = ref end
    return { refs = out }
  end

  function S.replies_restore(st)
    refs = {}
    for k, ref in pairs((st and st.refs) or {}) do
      local id = tonumber(k)
      if id and type(ref) == "table" then
        ref.id = id
        refs[id] = ref
      end
    end
    sync_compose()
    draw_history()
  end

  -- Passive sync: cursor in compose highlights its passage in history (scrolling if needed).
  local function on_compose_cursor()
    if api.nvim_get_current_win() ~= S.compose_win then return end
    local row = api.nvim_win_get_cursor(S.compose_win)[1]
    local ref = compose_ref_at_row(row)
    local new_active = ref and ref.id or nil
    if new_active ~= active_id then
      if active_id and refs[active_id] then start_fade(refs[active_id], nil, 0) end
      if new_active and refs[new_active] then start_fade(refs[new_active], nil, 1) end
      active_id = new_active
      draw_history()
      sync_compose()
    end
    if ref and api.nvim_win_is_valid(S.win) then
      local l1 = ref_span(ref)
      if l1 then
        api.nvim_win_call(S.win, function()
          local w0, w1 = vim.fn.line("w0"), vim.fn.line("w$")
          if l1 < w0 or l1 > w1 then
            local h = api.nvim_win_get_height(S.win)
            vim.fn.winrestview({ topline = math.max(1, l1 - math.floor(h / 2)) })
          end
        end)
      end
    end
  end

  api.nvim_create_autocmd({ "TextChanged", "TextChangedI", "TextChangedP" }, {
    buffer = S.compose_buf,
    callback = sync_compose,
  })
  api.nvim_create_autocmd({ "CursorMoved", "CursorMovedI", "WinEnter" }, {
    buffer = S.compose_buf,
    callback = on_compose_cursor,
  })
  api.nvim_create_autocmd("WinLeave", {
    buffer = S.compose_buf,
    callback = function()
      if active_id ~= nil then
        if refs[active_id] then start_fade(refs[active_id], nil, 0) end
        active_id = nil
        draw_history()
        sync_compose()
      end
    end,
  })

  -- Transcript keymaps
  vim.keymap.set("x", "q", S.reply_visual, { buffer = S.buf, nowait = true, desc = "Reply to selected passage in place" })
  vim.keymap.set("n", "q", S.reply_normal, { buffer = S.buf, nowait = true, desc = "Edit reply here, or reply to this line" })
  vim.keymap.set("n", "dd", S.reply_delete_here, { buffer = S.buf, nowait = true, desc = "Delete inline reply here" })
  vim.keymap.set("n", "gd", S.reply_jump_compose, { buffer = S.buf, nowait = true, desc = "Jump to this passage's reply in compose" })

  -- Compose keymaps
  vim.keymap.set("n", "gd", function() S.reply_jump_history(false) end,
    { buffer = S.compose_buf, nowait = true, desc = "Jump to quoted passage in history" })
end

return M

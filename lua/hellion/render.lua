-- Transcript layout, diffs, turns, ask cards, buffer painting, and redraw.
local api = vim.api
local md = require("hellion.markdown")
local tree = require("hellion.tree")
local anim = require("hellion.anim")
local header = require("hellion.header")
local row, wrap, inline, width, clock = md.row, md.wrap, md.inline, md.width, md.clock

local M = {}

local PRE = { { "  ", "Normal" } }
local USER_PRE = { { "▍ ", "HellionUserBar" } }
local GUIDE = { { "    " .. tree.SOLID .. " ", "HellionGuide" } }
local GUIDE_WRAP = { { "    " .. tree.SOLID .. "   ", "HellionGuide" } }
local THOUGHT_GUIDE = { { "  " .. tree.SOLID .. " ", "HellionGuide" } }

-- The least width rows are laid out for. It has to stay below any window worth
-- reading in: rows wider than theirs wrap, and a message's band falls apart.
local MIN_WIDTH = 10

local function pre_width(r)
  local n = 0
  for _, chunk in ipairs(r.pre or {}) do n = n + width(chunk[1]) end
  return n
end

local function sig(r)
  if not r.sig then
    local parts = { r.text, r.band or "", tostring(r.band_w or "") }
    for _, c in ipairs(r.pre or {}) do parts[#parts + 1] = c[1] .. c[2] end
    for _, c in ipairs(r.tail or {}) do parts[#parts + 1] = c[1] .. c[2] end
    for _, h in ipairs(r.hls) do parts[#parts + 1] = h[1] .. "," .. h[2] .. h[3] .. (h[4] or "") end
    for _, im in ipairs(r.imgs or {}) do parts[#parts + 1] = "img" .. im.col .. "," .. im.n end
    r.sig = table.concat(parts, "\1")
  end
  return r.sig
end

-- The image under the cursor in the transcript: its message and which of the
-- message's images it is.
function M.image_at(S, l, col)
  local m = S.marks[l]
  for _, im in ipairs(m and m.row and m.row.imgs or {}) do
    if col >= im.col and col < im.e then return m.item, im.k end
  end
end

function M.text_width(S)
  local info = vim.fn.getwininfo(S.win)[1]
  local w = info.width - info.textoff - 3
  if md.MAX_WIDTH > 0 then w = math.min(md.MAX_WIDTH, w) end
  return math.max(MIN_WIDTH, w)
end

function M.tool_is_open(S, item)
  return S.open_tools[item.id] or false
end

function M.thought_is_open(S, item)
  local v = S.open_tools[item.id]
  if v ~= nil then return v end
  if not S.thought_live then return false end
  return item.live == true or S.fading_thought == item.id or anim.stream.active(item)
end

function M.ask_mark(q, on)
  return q.multi and (on and "☑ " or "☐ ") or (on and "● " or "○ ")
end

function M.ask_ready(S, item)
  for qi in ipairs(item.ask.questions or {}) do
    local p = (S.ASK.picks[item.id] or {})[qi]
    if not (p and (next(p.set) or (p.other and p.other ~= ""))) then return false end
  end
  return true
end

function M.agent_figures(a)
  local parts = {}
  if a.tools then parts[#parts + 1] = ("%d tool%s"):format(a.tools, a.tools == 1 and "" or "s") end
  if a.tokens and a.tokens > 0 then parts[#parts + 1] = ("%dk tokens"):format(math.floor(a.tokens / 1000 + 0.5)) end
  if a.start then
    parts[#parts + 1] = clock((a.done and (a.finish or a["end"]) or os.time()) - a.start)
  end
  return table.concat(parts, " · ")
end

-- Each [Image #N] of a message: highlighted, and where it is (r.imgs: its
-- columns, N, and which image of the message it is, k) so <CR> on it opens it. (Kept whole by the wrap:
-- message_rows puts a no-break space in it.)
local IMAGE_TOKEN = "%[Image\194\160#(%d+)%]"
local function image_rows(rows)
  local k = 0
  for _, r in ipairs(rows) do
    for s0, n, e0 in r.text:gmatch("()" .. IMAGE_TOKEN .. "()") do
      k = k + 1
      r.imgs = r.imgs or {}
      r.imgs[#r.imgs + 1] = { col = s0 - 1, e = e0 - 1, n = tonumber(n), k = k }
      r.hls[#r.hls + 1] = { s0 - 1, e0 - 1, "HellionImage", 110 }
    end
  end
  return rows
end

local function truncate_preview(s, max_w)
  s = (s or ""):gsub("%s+", " "):gsub("^%s+", ""):gsub("%s+$", "")
  if max_w <= 1 then return "" end
  if width(s) <= max_w then return s end
  local out = ""
  for i = 1, vim.fn.strchars(s) do
    local ch = vim.fn.strcharpart(s, i - 1, 1)
    if width(out .. ch) > max_w - 1 then break end
    out = out .. ch
  end
  return out .. "…"
end

local function message_rows(text, w, pre, base, S, item_id)
  local whole = vim.trim(text):match('^<pasted_content id="[^"]*">\n(.*)\n</pasted_content id="[^"]*">$')
  if whole and not whole:find("<pasted_content id=", 1, true) then text = whole end
  local rows, pasted = {}, false
  local extra = { pre = pre, band = "HellionUserBand", band_w = w }
  local lines = vim.split(text, "\n", { plain = true })
  local i, qi = 1, 0
  while i <= #lines do
    local line = lines[i]
    if line:match('^%s*<pasted_content id="[^"]*">%s*$') then
      pasted = true
      rows[#rows + 1] = row("pasted", { { 0, 6, "HellionUserTime" } }, extra)
      i = i + 1
    elseif pasted and line:match('^%s*</pasted_content id="[^"]*">%s*$') then
      pasted = false
      i = i + 1
    elseif pasted then
      local lead = line:match("^%s*")
      for _, r in ipairs(wrap({ { line:sub(#lead + 1), "HellionPasted" } }, w - 2, "│ " .. lead, "│ " .. lead, extra)) do
        table.insert(r.hls, 1, { 0, #"│ ", "HellionQueuedBar" })
        rows[#rows + 1] = r
      end
      i = i + 1
    elseif line:match("^>") then
      local q = {}
      while i <= #lines and lines[i]:match("^>") do
        q[#q + 1] = (lines[i]:gsub("^> ?", ""))
        i = i + 1
      end
      if i <= #lines and lines[i] == "" then i = i + 1 end
      while #q > 0 and not q[1]:match("%S") do table.remove(q, 1) end
      while #q > 0 and not q[#q]:match("%S") do table.remove(q) end
      if #q > 0 then
        qi = qi + 1
        local qkey = item_id and ("quote:" .. tostring(item_id) .. ":" .. qi) or nil
        local qopen = qkey and S and S.open_quotes and S.open_quotes[qkey]
        local qf = qkey and S and anim.fold.active(S, qkey)
        local show_body = qopen or (qf ~= nil)
        local show_closed_head = (not qopen) or (qf and qf.dir == "close" and qf.progress >= 0.4)
        local qextra = { pre = pre, band = "HellionUserBand", band_w = w, quote_key = qkey }
        local first = q[1]
        local count = #q > 1 and (" · " .. #q .. " lines") or ""
        local icon = show_closed_head and "↪ " or "↴ "
        local room = math.max(8, (w - 2) - width(icon) - width(count))
        local head_txt = show_closed_head and truncate_preview(first, room) or "quote"
        local hdr = icon .. head_txt .. count
        local hls = {
          { 0, #icon, "HellionUserQuoteTag" },
          { #icon, #icon + #head_txt, show_closed_head and "HellionUserQuote" or "HellionUserTime" },
        }
        if count ~= "" then hls[#hls + 1] = { #icon + #head_txt, #hdr, "HellionUserTime" } end
        local qrows = { row(hdr, hls, qextra) }
        if show_body then
          for _, ql in ipairs(q) do
            if ql == "" then
              qrows[#qrows + 1] = row("│", { { 0, #"│", "HellionQueuedBar" } }, qextra)
            else
              local lead = ql:match("^%s*")
              for _, r in ipairs(wrap({ { ql:sub(#lead + 1), "HellionUserQuote" } }, w - 2, "│ " .. lead, "│ " .. lead, qextra)) do
                table.insert(r.hls, 1, { 0, #"│ ", "HellionQueuedBar" })
                qrows[#qrows + 1] = r
              end
            end
          end
          if qf then qrows = anim.fold.clip_rows(S, qkey, qrows, false) end
        end
        vim.list_extend(rows, qrows)
      end
    else
      -- (a no-break space: the wrap never splits an image's label)
      line = line:gsub("%[Image #(%d+)%]", "[Image\194\160#%1]")
      vim.list_extend(rows, wrap(inline(line, base), w - 2, "", "", extra))
      i = i + 1
    end
  end
  return image_rows(rows)
end

local function render_user(S, item, w, closed)
  local tail = { { item.ts .. " ", "HellionUserTime" } }
  if item.images then
    table.insert(tail, 1, { ("%d image%s · <leader>ap · "):format(#item.images, #item.images == 1 and "" or "s"), "HellionUserTime" })
  end
  if closed then table.insert(tail, 1, { "folded · ", "HellionUserTime" }) end
  local rew = S.rewind and S.rewind.item == item and S.rewind
  if rew then
    table.insert(tail, 1, { rew.state == "finding" and "rewind · finding… · x cancel · "
      or "rewind to before this · <CR> pick · x cancel · ", "HellionUserTime" })
  end
  local rows = { row("", {}, { pre = USER_PRE, band = "HellionUserBand", band_w = w, tail = tail }) }
  vim.list_extend(rows, message_rows(item.text, w, USER_PRE, "HellionUser", S, item.id))
  if rew and rew.state == "choose" then
    rows[#rows + 1] = row("", {}, { pre = USER_PRE, band = "HellionUserBand", band_w = w })
    local labels = vim.deepcopy(rew.options)
    local has_out = false
    for _, o in ipairs(labels) do if o:lower():find("never mind") or o:lower():find("cancel") then has_out = true end end
    if not has_out then labels[#labels + 1] = "cancel" end
    for i, label in ipairs(labels) do
      local on = i == (rew.sel or 1)
      local num = ("%d. "):format(i)
      local text = (on and "❯ " or "  ") .. num .. label
      local at = on and #"❯ " or #"  "
      rows[#rows + 1] = row(text, on and { { 0, #text, "HellionPick" } }
        or { { at, at + #num, "HellionDim" }, { at + #num, #text, "HellionUser" } },
        { pre = USER_PRE, band = on and "HellionPick" or "HellionUserBand", band_w = w,
          rewind = i > #rew.options and { cancel = true, i = i } or { i = i } })
    end
    -- what restoring the conversation and code would do, before anything is written
    local notes = {}
    local idx
    for i, it in ipairs(S.items or {}) do if it == item then idx = i; break end end
    if idx then
      local turns_n, tools_n = 0, 0
      for i = idx, #S.items do
        local it = S.items[i]
        if it.kind == "user" then turns_n = turns_n + 1
        elseif it.kind == "tool" then tools_n = tools_n + 1 end
      end
      local parts = { turns_n > 1 and (turns_n .. " turns") or "this turn" }
      if tools_n > 0 then parts[#parts + 1] = tools_n .. (tools_n == 1 and " tool call" or " tool calls") end
      local from = (item.ts and item.ts ~= "") and (" from " .. item.ts) or ""
      notes[#notes + 1] = { "drops conversation" .. from .. " (" .. table.concat(parts, ", ") .. ")",
        turns_n > 1 and "HellionWarn" or "HellionDim" }
    end
    if rew.files then
      notes[#notes + 1] = { "code put back:", "HellionDim" }
      for _, f in ipairs(rew.files) do
        local skip = f.action == "skip"
        local t = (f.action == "delete" and "    − " or skip and "    ✗ " or "    ↺ ") .. f.path
          .. (f.action == "delete" and "  (made since, deleted)" or "")
          .. (skip and ("  (cannot be put back: " .. (f.why or "unknown") .. ")") or "")
          .. (f.yours and "  (your edits to it since are lost too)" or "")
        notes[#notes + 1] = { t, (f.yours or skip) and "HellionWarn" or "HellionDim" }
      end
    elseif rew.note then
      notes[#notes + 1] = { "code: " .. rew.note, "HellionDim" }
    end
    if #notes > 0 then rows[#rows + 1] = row("", {}, { pre = USER_PRE, band = "HellionUserBand", band_w = w }) end
    for _, nt in ipairs(notes) do
      local t = "  " .. nt[1]
      rows[#rows + 1] = row(t, { { 0, #t, nt[2] } }, { pre = USER_PRE, band = "HellionUserBand", band_w = w })
    end
  end
  rows[#rows + 1] = row("", {}, { pre = USER_PRE, band = "HellionUserBand", band_w = w })
  return rows
end

local function render_queued(S, item, w, closed)
  local waiting = item.kind == "pending"
  local pre = { { "▍ ", waiting and "HellionQueuedBar" or "HellionUserBar" } }
  local label = waiting and "queued " or ((closed and "folded · " or "") .. "sent while working · " .. item.ts .. " ")
  local tail = { { label, "HellionUserTime" } }
  if item.images then
    table.insert(tail, 1, { ("%d image%s · <leader>ap · "):format(#item.images, #item.images == 1 and "" or "s"), "HellionUserTime" })
  end
  local rows = { row("", {}, { pre = pre, band = "HellionUserBand", band_w = w, tail = tail }) }
  vim.list_extend(rows, message_rows(item.text, w, pre, waiting and "HellionQueued" or "HellionUser", S, item.id))
  rows[#rows + 1] = row("", {}, { pre = pre, band = "HellionUserBand", band_w = w })
  return rows
end

local function task_line(item)
  local what, desc, rest = "Task", item.summary or "", ""
  local d = desc:match('^Agent "(.*)" %w+$')
  if d then what, desc = "Agent", d
  else
    local c, r = desc:match('^Background command "(.*)" (.*)$')
    if c then what, desc, rest = "Shell", c, r:gsub("^completed ", ""):gsub("[()]", "") end
  end
  local stats = {}
  if item.tools then stats[#stats + 1] = ("%d tool%s"):format(item.tools, item.tools == 1 and "" or "s") end
  if item.tokens then stats[#stats + 1] = ("%dk"):format(math.floor(item.tokens / 1000 + 0.5)) end
  if item.ms then stats[#stats + 1] = clock(item.ms / 1000) end
  if rest ~= "" then stats[#stats + 1] = rest end
  return what, desc, table.concat(stats, " · ")
end

local function render_task(item, w)
  local ok = item.status == "completed"
  local what, desc, stats = task_line(item)
  local head = (ok and "✓ " or "✗ ") .. what
  local tail = (stats ~= "" and ("  " .. stats) or "") .. ((item.agent or item.shell) and "  ⏎" or "")
  local room = w - width(head) - 2 - width(tail)
  if width(desc) > room then desc = vim.fn.strcharpart(desc, 0, math.max(0, room - 1)) .. "…" end
  local text = head .. "  " .. desc .. tail
  return { row(text, {
    { 0, #head - #what, ok and "HellionToolDone" or "HellionToolError" },
    { #head - #what, #head, "HellionToolName" },
    { #head, #head + 2 + #desc, "HellionToolHint" },
    { #head + 2 + #desc, #text, "HellionDim" },
  }, { pre = PRE }) }
end

local function render_compact(S, item, w)
  local function k(n) return n and ("%dk"):format(math.floor(n / 1000 + 0.5)) or "?" end
  local stats = { item.trigger == "auto" and "auto" or "by you" }
  if item.pre or item.post then stats[2] = ("ctx %s → %s tok"):format(k(item.pre), k(item.post)) end
  if item.ms and item.ms > 1000 then stats[#stats + 1] = clock(item.ms / 1000) end
  local head = "── Compacted  " .. table.concat(stats, " · ") .. " "
  local text = head .. string.rep("─", math.max(3, w - width(head)))
  local rows = { row(text, {
    { 0, #"── ", "HellionDim" },
    { #"── ", #"── Compacted", "HellionHeading" },
    { #"── Compacted", #text, "HellionDim" },
  }, { pre = PRE }) }
  if (S.open_tools[item.id] or anim.fold.active(S, item.id)) and item.summary ~= "" then
    vim.list_extend(rows, md.markdown_rows(item.summary, PRE, w - 2, "HellionNote", S.diagram_source))
    if anim.fold.active(S, item.id) then rows = anim.fold.clip_rows(S, item.id, rows, false) end
  end
  return rows
end

local function diff_rows(item, w, limit)
  local rows, shown, more = {}, 0, 0
  local avail = math.max(MIN_WIDTH, w - width(GUIDE[1][1]) - 2)
  for _, f in ipairs(item.diff) do
    if item.name ~= "Edit" and item.name ~= "Write" or #item.diff > 1 then
      local name = vim.fn.fnamemodify(f.file, ":~:.")
      rows[#rows + 1] = row(name, { { 0, #name, "HellionToolHint" } }, { pre = GUIDE })
    end
    local ft = vim.filetype.match({ filename = f.file }) or ""
    for hi, h in ipairs(f.hunks) do
      local code = {}
      for i, l in ipairs(h.lines) do code[i] = l:sub(2) end
      local hls = md.code_highlights(code, ft)
      local old, new = h.old, h.new
      local width_n = #tostring(math.max(old, new) + #h.lines)
      if hi > 1 and (not limit or shown < limit) then
        local gap = string.rep(" ", width_n - 1) .. "⋯"
        rows[#rows + 1] = row(gap, { { 0, #gap, "HellionDim" } }, { pre = GUIDE })
      end
      for i, l in ipairs(h.lines) do
        local sign = l:sub(1, 1)
        local n
        if sign == "-" then n, old = old, old + 1
        elseif sign == "+" then n, new = new, new + 1
        else n, old, new = new, old + 1, new + 1 end
        if limit and shown >= limit then
          more = more + 1
        else
          shown = shown + 1
          local prefix = ("%" .. width_n .. "d %s "):format(n, sign == "+" and "+" or sign == "-" and "-" or " ")
          local text = prefix .. code[i]
          local line_hls = { { 0, width_n, "HellionDim" } }
          if sign == "+" then line_hls[2] = { width_n + 1, width_n + 2, "HellionDiffAddSign" } end
          if sign == "-" then line_hls[2] = { width_n + 1, width_n + 2, "HellionDiffDelSign" } end
          for _, c in ipairs(hls[i] or {}) do
            line_hls[#line_hls + 1] = { c[1] + #prefix, c[2] + #prefix, c[3] }
          end
          local band = sign == "+" and "HellionDiffAdd" or sign == "-" and "HellionDiffDel" or nil
          for k, piece in ipairs(md.wrap_code(text, line_hls, avail)) do
            local lead = k == 1 and "" or string.rep(" ", #prefix - 2)
            local hl2 = {}
            for _, c in ipairs(piece[2]) do hl2[#hl2 + 1] = { c[1] + #lead, c[2] + #lead, c[3] } end
            if band then table.insert(hl2, 1, { 0, #lead + #piece[1], band }) end
            rows[#rows + 1] = row(lead .. piece[1], hl2,
              { pre = k == 1 and GUIDE or GUIDE_WRAP, band = band, band_w = w })
          end
        end
      end
    end
  end
  if more > 0 then
    local t = ("… %d more line%s"):format(more, more == 1 and "" or "s")
    rows[#rows + 1] = row(t, { { 0, #t, "HellionDim" } }, { pre = GUIDE })
  end
  return rows
end

local function render_ask(S, item, w)
  local qs = item.ask.questions or {}
  local waiting = not item.output
  local picks = S.ASK.picks[item.id] or {}
  local parts = {}
  for _, q in ipairs(qs) do
    parts[#parts + 1] = (q.header ~= "" and (q.header .. ": ") or "") .. (q.answer or "…"):gsub("%s+", " ")
  end
  local head = item.ask.permission and "⏺ Approve" or "⏺ Ask"
  local hint = waiting and (item.ask.title or "waiting for your answer") or table.concat(parts, " · ")
  local room = w - width(head) - 2
  if width(hint) > room then hint = vim.fn.strcharpart(hint, 0, math.max(0, room - 1)) .. "…" end
  local text = head .. "  " .. hint
  local rows = { row(text, {
    { 0, #"⏺", waiting and "HellionHeading" or "HellionToolDone" },
    { #"⏺ ", #head, "HellionToolName" },
    { #head, #text, waiting and "HellionHeading" or "HellionToolHint" },
  }, { pre = PRE }) }
  if not waiting and not M.tool_is_open(S, item) then return rows end
  local avail = w - 8
  for qi, q in ipairs(qs) do
    if qi > 1 then rows[#rows + 1] = row("", {}, { pre = GUIDE }) end
    local lead = q.header ~= "" and (q.header .. "  ") or ""
    vim.list_extend(rows, wrap({ { lead, "HellionBold" }, { q.question, "HellionText" } }, avail, "", "", { pre = GUIDE }))
    local chosen, known = {}, {}
    local pick = picks[qi] or { set = {} }
    for label in tostring(q.answer or ""):gmatch("[^,]+") do chosen[vim.trim(label)] = true end
    for i, o in ipairs(q.options or {}) do
      known[o.label] = true
      local on
      if waiting then on = pick.set[i] else on = chosen[o.label] or q.answer == o.label end
      local mark = M.ask_mark(q, on)
      for _, r in ipairs(wrap({ { mark, on and "HellionToolDone" or "HellionDim" },
          { o.label, on and "HellionBold" or "HellionText" },
          { o.description ~= "" and ("  " .. o.description) or "", "HellionDim" } }, avail, "", "  ", { pre = GUIDE })) do
        if waiting then r.ask = { item = item, q = qi, i = i } end
        rows[#rows + 1] = r
      end
    end
    if waiting and not item.ask.no_other then -- (a permission takes no text of yours)
      local other = pick.other and pick.other ~= ""
      local mark = M.ask_mark(q, other)
      for _, r in ipairs(wrap({ { mark, other and "HellionToolDone" or "HellionDim" },
          { other and pick.other:gsub("%s+", " ") or "other…", other and "HellionBold" or "HellionDim" } }, avail, "", "  ", { pre = GUIDE })) do
        r.ask = { item = item, q = qi, i = #(q.options or {}) + 1 }
        rows[#rows + 1] = r
      end
    elseif q.answer then
      local own = {}
      for label in q.answer:gmatch("[^,]+") do
        if not known[vim.trim(label)] then own[#own + 1] = vim.trim(label) end
      end
      if #own > 0 then
        vim.list_extend(rows, wrap({ { "✎ ", "HellionToolDone" }, { table.concat(own, ", "):gsub("%s+", " "), "HellionBold" } }, avail, "", "  ", { pre = GUIDE }))
      end
    end
    if not waiting and q.note and q.note ~= "" then
      vim.list_extend(rows, wrap({ { "note  ", "HellionDim" }, { q.note, "HellionNote" } }, avail, "", "      ", { pre = GUIDE }))
    end
  end
  if waiting and (#qs > 1 or (qs[1] and qs[1].multi)) then
    rows[#rows + 1] = row("", {}, { pre = GUIDE })
    local ready = M.ask_ready(S, item)
    local t = "▶ send"
    local r = row(t, { { 0, #t, ready and "HellionHeading" or "HellionDim" } }, { pre = GUIDE })
    r.ask = { item = item, send = true }
    rows[#rows + 1] = r
  end
  if waiting and S.ASK.sending == item.id then
    local t = "sending…"
    rows[#rows + 1] = row(t, { { 0, #t, "HellionDim" } }, { pre = GUIDE })
  end
  return rows
end

local function render_tool(S, item, w)
  if item.ask then return render_ask(S, item, w) end
  local dot = not item.output and "HellionToolRunning"
    or item.output.error and "HellionToolError" or "HellionToolDone"
  local head = "⏺ " .. item.name
  local progs = item.progs and #item.progs > 0
    and (" · " .. table.concat(vim.list_slice(item.progs, 1, 4), ", ") .. (#item.progs > 4 and ", …" or "")) or ""
  local via = (item.via and (" via " .. item.via) or "") .. progs
  local hint = item.hint or ""
  local count = item.diff and ("+%d -%d"):format(item.add or 0, item.rm or 0) or ""
  local room = w - width(head) - #via - 2 - (count ~= "" and #count + 2 or 0)
  if width(hint) > room then hint = vim.fn.strcharpart(hint, 0, math.max(0, room - 1)) .. "…" end
  local text = head .. via .. (hint ~= "" and ("  " .. hint) or "")
  local hls = {
    { 0, #"⏺", dot },
    { #"⏺ ", #head, "HellionToolName" },
    { #head, #head + #via - #progs, "HellionDim" },
    { #head + #via - #progs, #head + #via - #progs + #" · ", "HellionDim" },
    { #head + #via - #progs + #" · ", #head + #via, "HellionCode" },
    { #head + #via, #text, "HellionToolHint" },
  }
  if count ~= "" then
    local at = #text + 2
    text = text .. "  " .. count
    local plus = count:match("^%S+")
    hls[#hls + 1] = { at, at + #plus, "HellionDiffAddCount" }
    hls[#hls + 1] = { at + #plus + 1, #text, "HellionDiffDelCount" }
  end
  local rows = { row(text, hls, { pre = PRE }) }
  local folding = anim.fold.active(S, item.id) ~= nil
  if not M.tool_is_open(S, item) and not folding then
    return anim.enter.decorate(S, item, rows)
  end
  if item.diff then
    if item.via_overlap then
      local t = "another command ran at the same time; some of this may be its"
      rows[#rows + 1] = row(t, { { 0, #t, "HellionDim" } }, { pre = GUIDE })
    end
    vim.list_extend(rows, diff_rows(item, w))
    return anim.enter.decorate(S, item, anim.fold.clip_rows(S, item.id, rows, false))
  end
  local function block(part, group)
    if not part or not part.body or part.body == "" then return end
    local lines = vim.split(part.body, "\n", { plain = true })
    local more = #lines - md.MAX_OUTPUT
    if more > 0 then lines = vim.list_slice(lines, 1, md.MAX_OUTPUT) end
    local bhls = group and {} or (part.lang == "bash" and md.shell_highlights(lines) or md.code_highlights(lines, part.lang))
    local avail = math.max(MIN_WIDTH, w - width(GUIDE[1][1]) - 2)
    for i, line in ipairs(lines) do
      local pieces = md.wrap_code(line, group and { { 0, #line, group } } or (bhls[i] or {}), avail)
      for k, piece in ipairs(pieces) do
        rows[#rows + 1] = row(piece[1], piece[2], { pre = k == 1 and GUIDE or GUIDE_WRAP })
      end
    end
    if more > 0 then
      local t = ("… %d more lines (gy copies all)"):format(more)
      rows[#rows + 1] = row(t, { { 0, #t, "HellionDim" } }, { pre = GUIDE })
    end
  end
  block(item.input)
  if item.input and item.output and item.output.body ~= "" then
    rows[#rows + 1] = row("", {}, { pre = GUIDE })
  end
  if item.output then
    block(item.output, item.output.error and "HellionOutputError"
      or (item.output.lang == "" and "HellionOutput") or nil)
  end
  return anim.enter.decorate(S, item, anim.fold.clip_rows(S, item.id, rows, false))
end

local function render_work(items, open, w)
  local tools, thoughts, names, order, failed, running = 0, 0, {}, {}, 0, nil
  for _, it in ipairs(items) do
    if it.kind == "tool" and not it.ask then
      tools = tools + 1
      if not names[it.name] then order[#order + 1] = it.name end
      names[it.name] = (names[it.name] or 0) + 1
      if it.output and it.output.error then failed = failed + 1 end
      if not it.output then running = it.name end
    elseif it.kind == "thought" then
      thoughts = thoughts + 1
    end
  end
  local text, hls = "", {}
  local function put(s, group)
    hls[#hls + 1] = { #text, #text + #s, group }
    text = text .. s
  end
  put(open and "▾ " or "▸ ", "HellionDim")
  put("work", "HellionWork")
  put((" · %d step%s"):format(tools, tools == 1 and "" or "s"), "HellionWork")
  if thoughts > 0 then put((" · %d thought%s"):format(thoughts, thoughts == 1 and "" or "s"), "HellionWork") end
  if failed > 0 then put((" · %d failed"):format(failed), "HellionToolError") end
  if running and open then put(" · running " .. running, "HellionToolName") end
  put("  ", "HellionDim")
  table.sort(order, function(a, b) return names[a] > names[b] end)
  for _, name in ipairs(order) do put(("  %s %d"):format(name, names[name]), "HellionDim") end
  -- the band starts after the arrow and its space
  return { row(text, hls, { pre = PRE, band = "HellionWorkBand", band_w = w, band_from = #(open and "▾ " or "▸ ") }) }
end

-- How many of the newest steps the folded block shows under its narration.
M.PEEK = 3

-- A turn's work block, split for the folded view: the narrations and steps
-- before the latest narration (the history), that narration, and what came
-- after it.
function M.work_parts(items)
  local cur
  for i = #items, 1, -1 do
    if items[i].kind == "text" then cur = i; break end
  end
  local hist, after = {}, {}
  for i, it in ipairs(items) do
    if cur and i < cur then hist[#hist + 1] = it
    elseif not cur or i > cur then after[#after + 1] = it end
  end
  return hist, cur and items[cur] or nil, after
end

-- What an open group of tool calls holds is a tree node under the group's
-- row (see tree.lua): set in by 2, with the dotted guide.
local GROUP_IN = { "  ", "Normal" }
local indented = tree.nest

-- (an approval waits outside the block, in plain sight; answered, it is one
-- more thing that happened. A question always stays outside.)
local function is_work_item(it)
  return (it.kind == "tool" and (not it.ask or (it.ask.permission and it.output ~= nil)))
    or it.kind == "thought"
    or (it.kind == "task" and it.inline)
end

local function turns_of(list)
  local turns, cur = {}, nil
  for _, item in ipairs(list) do
    if item.kind == "user" or item.kind == "queued" or item.kind == "compact"
        or (item.kind == "task" and not item.inline) then
      cur = { id = item.id, user = item, body = {} }
      turns[#turns + 1] = cur
    else
      if not cur then
        cur = { id = "start", body = {} }
        turns[#turns + 1] = cur
      end
      cur.body[#cur.body + 1] = item
    end
  end
  -- One work block per turn: every step, thought and inline task, and the
  -- narration between them (text with more work after it). A waiting approval
  -- and the answer (the text after the last step) stay outside, after it.
  -- A question splits the turn: the text right before it is what it asks
  -- about, so that stays in sight too, and the work after it is a new block.
  for _, t in ipairs(turns) do
    local segs, part, nblock = {}, {}, 0
    local function flush()
      local last, block, tools, in_block = 0, {}, 0, {}
      for i, it in ipairs(part) do
        if is_work_item(it) then last = i end
      end
      for i, it in ipairs(part) do
        if is_work_item(it) or (i < last and it.kind == "text" and not it.summary) then
          block[#block + 1] = it
          if it.kind == "tool" and not it.ask then tools = tools + 1 end
        end
      end
      if tools > 0 and #block > 1 then
        for _, it in ipairs(block) do in_block[it] = true end
      end
      local placed = false
      for _, it in ipairs(part) do
        if not in_block[it] then
          segs[#segs + 1] = { kind = "item", item = it }
        elseif not placed then
          placed, nblock = true, nblock + 1
          segs[#segs + 1] = { kind = "work", items = block,
            key = "work:" .. t.id .. (nblock > 1 and (":" .. nblock) or "") }
        end
      end
      part = {}
    end
    for _, it in ipairs(t.body) do
      if it.kind == "tool" and it.ask and not it.ask.permission then
        flush()
        segs[#segs + 1] = { kind = "item", item = it }
      else
        part[#part + 1] = it
      end
    end
    flush()
    t.segs = segs
  end
  return turns
end

local function render_panel(p, w)
  local inner = math.max(MIN_WIDTH, w - 2)
  local foot = p.footer or (p.kind == "usage" and "Esc close" or "j/k move · <CR>/1-9 pick · Esc close")
  local tail = { { (p.subtitle and (p.subtitle .. " · ") or "") .. foot .. " ", "HellionUserTime" } }
  local rows = {
    row("", {}, { pre = USER_PRE, band = "HellionUserBand", band_w = w, tail = tail, panel = { i = 0 } }),
    row(p.title or "", { { 0, #(p.title or ""), "HellionHeading" } },
      { pre = USER_PRE, band = "HellionUserBand", band_w = w, panel = { i = 0 } }),
    row("", {}, { pre = USER_PRE, band = "HellionUserBand", band_w = w, panel = { i = 0 } }),
  }
  if p.kind == "usage" then
    local BAR_W = 16
    for idx, it in ipairs(p.items or {}) do
      local lbl = "  " .. (it.label or "?")
      rows[#rows + 1] = row(lbl, { { 2, #lbl, "HellionText" } },
        { pre = USER_PRE, band = "HellionUserBand", band_w = w, panel = { i = 0 } })
      if it.pct ~= nil then
        local filled = math.max(0, math.min(BAR_W, math.floor(it.pct / 100 * BAR_W + 0.5)))
        local bar_fill = string.rep("█", filled)
        local bar_rest = string.rep("░", BAR_W - filled)
        local desc = it.desc and it.desc ~= "" and ("  " .. it.desc) or ""
        local line = "  " .. bar_fill .. bar_rest .. desc
        local bar_hl = it.pct >= 80 and "HellionToolError" or it.pct >= 50 and "HellionHeading" or "HellionToolDone"
        local f_end = 2 + #bar_fill
        local r_end = f_end + #bar_rest
        local hls = {}
        if #bar_fill > 0 then hls[#hls + 1] = { 2, f_end, bar_hl } end
        if #bar_rest > 0 then hls[#hls + 1] = { f_end, r_end, "HellionRule" } end
        if #desc > 0 then hls[#hls + 1] = { r_end, #line, "HellionDim" } end
        rows[#rows + 1] = row(line, hls, { pre = USER_PRE, band = "HellionUserBand", band_w = w, panel = { i = 0 } })
      elseif it.desc and it.desc ~= "" then
        local line = "  " .. it.desc
        rows[#rows + 1] = row(line, { { 2, #line, "HellionDim" } },
          { pre = USER_PRE, band = "HellionUserBand", band_w = w, panel = { i = 0 } })
      end
      if idx < #p.items then
        rows[#rows + 1] = row("", {}, { pre = USER_PRE, band = "HellionUserBand", band_w = w, panel = { i = 0 } })
      end
    end
  else
    for i, it in ipairs(p.items or {}) do
      local on = i == (p.sel or 1)
      local mark = on and "❯ " or (it.current and "● " or "  ")
      local num = i <= 9 and (tostring(i) .. ". ") or "   "
      local label = it.label or ""
      local desc = it.desc and it.desc ~= "" and ("  " .. it.desc) or ""
      local text = mark .. num .. label .. desc
      if width(text) > inner then text = vim.fn.strcharpart(text, 0, math.max(1, inner - 1)) .. "…" end
      local m_end = #mark
      local n_end = m_end + #num
      local l_end = math.min(#text, n_end + #label)
      local hls = on and { { 0, #text, "HellionPick" } } or {
        { 0, m_end, it.current and "HellionToolDone" or "HellionDim" },
        { m_end, n_end, "HellionDim" },
        { n_end, l_end, it.current and "HellionBold" or "HellionText" },
        { l_end, #text, "HellionDim" },
      }
      rows[#rows + 1] = row(text, hls, {
        pre = USER_PRE,
        band = on and "HellionPick" or "HellionUserBand",
        band_w = w,
        panel = { i = i },
      })
    end
  end
  local extra = type(p.extra) == "function" and p.extra() or p.extra
  if type(extra) == "table" and #extra > 0 then
    rows[#rows + 1] = row("", {}, { pre = USER_PRE, band = "HellionUserBand", band_w = w, panel = { i = 0 } })
    for _, ex in ipairs(extra) do
      rows[#rows + 1] = row(ex.text or "", ex.hls or {},
        { pre = USER_PRE, band = "HellionUserBand", band_w = w, panel = { i = 0 } })
    end
  end
  rows[#rows + 1] = row("", {}, { pre = USER_PRE, band = "HellionUserBand", band_w = w, panel = { i = 0 } })
  return rows
end

-- Text an agent is still writing (ACP streams it), buffered and revealed at
-- 30 FPS with a truecolor fade-in trail, drawn as the markdown it will be once
-- whole so nothing changes look or reflows when it ends. The part up to the
-- last blank line outside a code fence is settled and cached; only the block
-- still being written is drawn again on each update.
local function live_rows(S, it, w, pre, base)
  local text = anim.stream.text(it)
  pre = pre or PRE
  base = base or (it.summary and "HellionNote" or nil)
  local body_w = math.max(MIN_WIDTH, w - 2)
  local cut, fence, pos = 0, false, 1
  while true do
    local e = text:find("\n", pos, true)
    if not e then break end
    local line = text:sub(pos, e - 1)
    if line:match("^%s*```") or line:match("^%s*~~~") then fence = not fence
    elseif not fence and not line:find("%S") then cut = e end
    pos = e + 1
  end
  local rows = {}
  if cut > 0 then
    local key = table.concat({ "l", it.id, w, pre == THOUGHT_GUIDE and "t" or pre == GUIDE and "g" or "p", cut, S.diagram_epoch }, ":")
    if not S.cache[key] then
      S.cache[key] = md.markdown_rows(text:sub(1, cut), pre, body_w, base, S.diagram_source)
    end
    vim.list_extend(rows, S.cache[key])
  end
  local tail = md.markdown_rows(text:sub(cut + 1), pre, body_w, base, S.diagram_source)
  if #rows > 0 and #tail > 0 then rows[#rows + 1] = row("", {}, { pre = pre }) end
  return anim.stream.decorate(S, it, vim.list_extend(rows, tail), base)
end

local function thought_preview(text)
  for _, line in ipairs(vim.split(text or "", "\n", { plain = true })) do
    local s = vim.trim(line):gsub("^#+%s*", ""):gsub("^[-*>]+%s*", ""):gsub("%*%*", ""):gsub("`", "")
    s = vim.trim(s)
    if s ~= "" then return s end
  end
  return ""
end

local function render_thought(S, item, w)
  local folding = anim.fold.active(S, item.id) ~= nil
  local open = M.thought_is_open(S, item) or folding
  local streaming = item.live or anim.stream.active(item)
  -- In bottom-bar mode, the bottom status row serves as the "∴ Thinking" footer
  -- while live, and "∵ Thought" caps the top once settled.
  if S.thought_bottom and S.thought_live and item.live and open and not folding then
    local body_w = math.max(MIN_WIDTH, w - width(THOUGHT_GUIDE[1][1]))
    local body = live_rows(S, item, body_w, THOUGHT_GUIDE, "HellionThought")
    if #body > 0 then return body end
  end
  local glyph, preview_hl = anim.fold.thought_head(S, item, open)
  local label = item.live and "Thinking" or "Thought"
  local hls = {
    { 0, #glyph + #label, "HellionThoughtHead" },
  }
  local head = glyph .. label
  if preview_hl then
    local preview = thought_preview(item.text)
    if preview ~= "" then
      local sep = "  "
      local room = w - width(head) - width(sep)
      if room >= 12 then
        if width(preview) > room then
          local n = vim.fn.strchars(preview)
          while n > 1 and width(vim.fn.strcharpart(preview, 0, n)) > room - 1 do n = n - 1 end
          preview = vim.fn.strcharpart(preview, 0, n) .. "…"
        end
        hls[#hls + 1] = { #head + #sep, #head + #sep + #preview, preview_hl }
        head = head .. sep .. preview
      end
    end
  end
  local rows = { row(head, hls, { pre = PRE }) }
  if not open then return rows end
  local body_w = math.max(MIN_WIDTH, w - width(THOUGHT_GUIDE[1][1]))
  local body = streaming and live_rows(S, item, body_w, THOUGHT_GUIDE, "HellionThought")
    or md.markdown_rows(item.text, THOUGHT_GUIDE, body_w - 2, "HellionThought", S.diagram_source)
  vim.list_extend(rows, body)
  return anim.fold.clip_rows(S, item.id, rows, true)
end

local function agent_header(S, a, w)
  local head = "Agent  " .. (a.description or "")
  local kind = table.concat(vim.tbl_filter(function(x) return x and x ~= "" end, { a.type, a.model }), " · ")
  local state = a.done and ("done " .. os.date("%H:%M", math.floor(a["end"] or 0))) or "running"
  local facts = kind .. "  " .. M.agent_figures(a) .. "  " .. state
  local keys = "- the list"
  local rows = {
    row(head, { { 0, 5, "HellionToolName" }, { 7, #head, "HellionHeading" } }, { pre = PRE }),
    row(facts, { { 0, #kind, "HellionToolHint" }, { #kind, #facts - #state, "HellionDim" },
      { #facts - #state, #facts, a.done and "HellionToolDone" or "HellionToolName" } }, { pre = PRE }),
    row(keys, { { 0, #keys, "HellionDim" } }, { pre = PRE }),
  }
  if a.now and not a.done then
    local now = "now  " .. a.now
    if width(now) > w then now = vim.fn.strcharpart(now, 0, w - 1) .. "…" end
    table.insert(rows, 3, row(now, { { 0, 3, "HellionDim" }, { 5, #now, "HellionToolHint" } }, { pre = PRE }))
  end
  if S.items[1] and S.items[1].kind == "text" then
    rows[#rows + 1] = row("", {}, { pre = PRE })
    rows[#rows + 1] = row("Report", { { 0, 6, "HellionHeading" } }, { pre = PRE })
  end
  return rows
end

local function shell_header(S, sh, w)
  local head = "Shell  " .. (sh.description ~= "" and sh.description or sh.command:match("[^\n]*"))
  if width(head) > w then head = vim.fn.strcharpart(head, 0, w - 1) .. "…" end
  local state
  if sh.done then
    state = (sh.exit ~= "" and sh.exit or sh.status) .. " · " .. os.date("%H:%M", math.floor(sh["end"] or 0))
      .. (sh.start and sh["end"] and (" · " .. clock(sh["end"] - sh.start)) or "")
  else
    state = "running " .. (sh.start and clock(os.time() - sh.start) or "")
  end
  local bad = sh.done and sh.status ~= "completed"
  local keys = "- the list"
  local rows = {
    row(head, { { 0, 5, "HellionShell" }, { 7, #head, "HellionHeading" } }, { pre = PRE }),
    row(state, { { 0, #state, bad and "HellionToolError" or sh.done and "HellionToolDone" or "HellionShell" } }, { pre = PRE }),
    row(keys, { { 0, #keys, "HellionDim" } }, { pre = PRE }),
    row("", {}, { pre = PRE }),
  }
  vim.list_extend(rows, md.code_rows(sh.command, "bash", PRE, w - 2, S.diagram_source))
  rows[#rows + 1] = row("", {}, { pre = PRE })
  rows[#rows + 1] = row("Output", { { 0, 6, "HellionHeading" } }, { pre = PRE })
  return rows
end

local diagram_dir = (vim.env.XDG_RUNTIME_DIR or "/tmp") .. "/hellion/diagrams/elk"
local drawing = {}

local function diagram_svg(d, done)
  local out = ("%s/%s.svg"):format(diagram_dir, d.hash)
  if vim.uv.fs_stat(out) then return out end
  if not drawing[d.hash] then
    drawing[d.hash] = true
    vim.fn.mkdir(diagram_dir, "p")
    vim.system(vim.list_extend(vim.deepcopy(md.D2), { out }), { stdin = d.body, text = true },
      vim.schedule_wrap(function(res)
        drawing[d.hash] = nil
        if res.code ~= 0 then
          vim.notify("d2 could not draw a diagram:\n" .. (res.stderr or ""), vim.log.levels.WARN)
        elseif done then
          done(out)
        end
      end))
  end
end

local function place_diagrams(S, from)
  if not (Snacks and Snacks.image) then return end
  for l, p in pairs(S.placed) do
    if l >= from then pcall(function() p:close() end); S.placed[l] = nil end
  end
  for l = from, #S.last_rows do
    local r = S.last_rows[l]
    if r.anchor and r.diagram and not S.placed[l] then
      local svg = diagram_svg(r.diagram, function()
        place_diagrams(S, #S.last_rows + 1)
        place_diagrams(S, 1)
      end)
      if svg then
        local ok, p = pcall(Snacks.image.placement.new, S.buf, svg, {
          pos = { l, 0 }, inline = true, auto_resize = true,
          max_width = M.text_width(S), max_height = 30,
        })
        if ok then S.placed[l] = p end
      end
    end
  end
end

local function paint(S, rows)
  local from = 1
  while from <= #rows and from <= #S.last_rows
      and (rows[from] == S.last_rows[from] or sig(rows[from]) == sig(S.last_rows[from])) do
    from = from + 1
  end
  if from > #rows and #rows == #S.last_rows then return false end
  local lines = {}
  for i = from, #rows do
    local t = rows[i].text
    lines[#lines + 1] = t:find("\n", 1, true) and t:gsub("\n", " ") or t
  end
  vim.bo[S.buf].modifiable = true
  api.nvim_buf_set_lines(S.buf, from - 1, -1, false, lines)
  vim.bo[S.buf].modifiable = false
  vim.bo[S.buf].modified = false
  api.nvim_buf_clear_namespace(S.buf, S.ns, from - 1, -1)
  S.pre_ids = S.pre_ids or {}
  for i = from, math.max(#rows, #S.pre_ids) do S.pre_ids[i] = nil end
  local set = api.nvim_buf_set_extmark
  for i = from, #rows do
    local r = rows[i]
    local l = i - 1
    if r.pre then
      S.pre_ids[i] = set(S.buf, S.ns, l, 0, { virt_text = r.pre, virt_text_pos = "inline", right_gravity = false })
    end
    if r.band then
      set(S.buf, S.ns, l, r.band_from or 0, { end_col = #r.text, hl_group = r.band, priority = 50 })
      local tail_w = 0
      for _, chunk in ipairs(r.tail or {}) do tail_w = tail_w + width(chunk[1]) end
      local pad = r.band_w + 2 - pre_width(r) - width(r.text) - tail_w
      local virt = { { string.rep(" ", math.max(1, pad)), r.band } }
      for _, chunk in ipairs(r.tail or {}) do virt[#virt + 1] = chunk end
      set(S.buf, S.ns, l, #r.text, { virt_text = virt, virt_text_pos = "inline" })
    end
    for _, h in ipairs(r.hls) do
      if h[2] > h[1] then
        pcall(set, S.buf, S.ns, l, h[1], { end_col = math.min(h[2], #r.text), hl_group = h[3], priority = h[4] or 100 })
      end
    end
  end
  S.last_rows = rows
  place_diagrams(S, from)
  return true
end

local function build(S)
  local w = M.text_width(S)
  if w ~= S.cur_width then S.cache, S.cur_width = {}, w end
  local function cached(key, fn)
    if not S.cache[key] then S.cache[key] = fn() end
    return S.cache[key]
  end
  local rows, last_kind, last_parent = {}, nil, nil
  S.work_hist_n = S.work_hist_n or {}
  S.marks, S.key_first = {}, {}
  -- parent: the key of the tree node the rows nest under; body: the guide
  -- char the node draws down its own body (see tree.lua). A gap row between
  -- nested nodes carries the guide too.
  local function emit(list, key, kind, item, turn, parent, body)
    local tight = kind == "tool"
      or (parent ~= nil and (kind == "thought" or kind == "work" or (kind == "text" and last_kind == "work")))
    local no_gap = (tight and (last_kind == "tool" or last_kind == "work" or (last_parent ~= nil and last_kind ~= "task")))
      or (S.thought_bottom and S.thought_live and kind == "working" and S.tail_live == "thought")
    if #rows > 0 and not no_gap then
      local m = { key = key, kind = "gap", item = item, turn = turn, off = -1, parent = parent,
        levels = tree.levels(key, -1, nil, parent) }
      rows[#rows + 1] = tree.decorate(S, m, row("", {}, { pre = parent and tree.gap_pre() or PRE }))
      S.marks[#rows] = m
    end
    S.key_first[key] = S.key_first[key] or (#rows + 1)
    for off, r in ipairs(list) do
      local m = { key = key, kind = kind, item = item, turn = turn, off = off - 1, parent = parent,
        levels = tree.levels(key, off - 1, body, parent) }
      r = tree.decorate(S, m, r)
      m.row = r
      rows[#rows + 1] = r
      S.marks[#rows] = m
    end
    last_kind, last_parent = kind, parent
  end
  local main, pending = {}, {}
  for _, it in ipairs(S.items) do
    if it.kind == "pending" then pending[#pending + 1] = it
    elseif anim.enter.visible(S, it) then main[#main + 1] = it end
  end
  -- If the previously live trailing thought just settled in bottom-bar mode,
  -- keep it open while the upward spine wave plays, then auto-fold when done.
  if S.thought_bottom and S.thought_live and S.tail_live == "thought" and S.tail_live_id then
    for i = #main, 1, -1 do
      if main[i].id == S.tail_live_id then
        if not main[i].live then S.fading_thought = S.tail_live_id end
        break
      end
    end
  end
  S.turns = turns_of(main)
  if S.view and S.view.it.kind == "shell" then
    emit(shell_header(S, S.view.it, w), "header", "header", nil, nil)
    local body = S.view.body or ""
    emit(body ~= "" and md.code_rows(body, "", PRE, w - 2, S.diagram_source)
      or { row("(no output yet)", { { 0, 15, "HellionDim" } }, { pre = PRE }) },
      "output", "output", nil, nil)
    return rows
  end
  if S.view then emit(agent_header(S, S.view.it, w), "header", "header", nil, nil)
  else emit(header.rows(S, w, PRE), "header", "header", nil, nil) end
  local function emit_task(it, t)
    emit(cached(table.concat({ "k", it.id, w }, ":"), function() return render_task(it, w) end), it.id, "task", it, t)
  end
  local function emit_thought(it, t, parent, tw)
    local open = M.thought_is_open(S, it)
    local dynamic = it.live or anim.stream.active(it) or (anim.fold.active(S, it.id) ~= nil)
    local list = dynamic and render_thought(S, it, tw)
      or cached(table.concat({ "th", it.id, tw, tostring(open), #it.text, S.diagram_epoch }, ":"),
        function() return render_thought(S, it, tw) end)
    if parent then list = indented(list) end
    emit(list, it.id, "thought", it, t, parent, tree.SOLID)
  end
  local function tool_rows(it, tw)
    return (anim.fold.active(S, it.id) or anim.enter.active(S, it.id)) and render_tool(S, it, tw)
      or cached(table.concat({ "t", it.id, tw, tostring(M.tool_is_open(S, it)),
        it.output and #it.output.body or -1, it.ask and not it.output and S.ASK.epoch or "" }, ":"),
        function() return render_tool(S, it, tw) end)
  end
  local function emit_tool(it, t, parent, tw)
    local tlist = tool_rows(it, tw)
    if parent then tlist = indented(tlist) end
    emit(tlist, it.id, "tool", it, t, parent, tree.SOLID)
  end
  local function emit_text(it, t)
    if it.kind == "task" then return emit_task(it, t) end
    if it.kind == "thought" then return emit_thought(it, t, nil, w) end
    if it.kind == "tool" then return emit_tool(it, t, nil, w) end
    if it.live or anim.stream.active(it) then return emit(live_rows(S, it, w), it.id, "text", it, t) end
    emit(cached(table.concat({ "a", it.id, w, #it.text, S.diagram_epoch }, ":"),
      function() return md.markdown_rows(it.text, PRE, w - 2, it.summary and "HellionNote" or nil, S.diagram_source) end),
      it.id, "text", it, t)
  end
  for ti, t in ipairs(S.turns) do
    local closed = S.turn_closed[t.id]
    if t.user and t.user.kind == "compact" and S.compaction_running and S.compaction_running(t) then
      -- (its trigger and sizes are on the status row until it is done)
    elseif t.user and t.user.kind == "compact" then
      local clist = anim.fold.active(S, t.id) and render_compact(S, t.user, w)
        or cached(table.concat({ "c", t.id, w, tostring(S.open_tools[t.id] or false) }, ":"),
          function() return render_compact(S, t.user, w) end)
      emit(clist, t.id, "compact", t.user, t)
    elseif t.user and t.user.kind == "task" then
      emit(cached(table.concat({ "k", t.id, w }, ":"), function() return render_task(t.user, w) end),
        t.id, "task", t.user, t)
    elseif t.user then
      local render_fn = t.user.kind == "queued"
        and function() return render_queued(S, t.user, w, closed) end
        or function() return render_user(S, t.user, w, closed) end
      local qprefix = "quote:" .. tostring(t.user.id) .. ":"
      local qanim = false
      for fk in pairs(S.folds or {}) do
        if fk:sub(1, #qprefix) == qprefix then qanim = true; break end
      end
      local rew_src = S.rewind
      local ulist = qanim and render_fn()
        or cached(table.concat({ "u", t.id, w, tostring(closed), S.quote_epoch or 0,
          rew_src and rew_src.item == t.user and (rew_src.state .. (rew_src.epoch or 0)) or "" }, ":"),
          render_fn)
      emit(ulist, t.id, "user", t.user, t)
    end
    if not closed or not t.user then
      local hold_text
      for si, seg in ipairs(t.segs) do
        if seg.kind == "item" then
          if seg.item ~= hold_text then emit_text(seg.item, t) end
        else
          local g = seg.key
          local open = S.work_open[g] == true
          local wfold = anim.fold.active(S, g)
          emit(render_work(seg.items, open, w), g, "work", nil, t)
          local wi = w - #GROUP_IN[1]
          local hist, cur, after = M.work_parts(seg.items)
          local function emit_child(it)
            if it.kind == "task" then
              emit(indented(cached(table.concat({ "k", it.id, wi }, ":"), function() return render_task(it, wi) end)),
                it.id, "task", it, t, g)
            elseif it.kind == "tool" then
              emit_tool(it, t, g, wi)
            elseif it.kind == "thought" then
              emit_thought(it, t, g, wi)
            elseif it.kind == "text" then
              local list = (it.live or anim.stream.active(it)) and live_rows(S, it, wi, PRE)
                or cached(table.concat({ "n", it.id, wi, #it.text, S.diagram_epoch }, ":"),
                  function() return md.markdown_rows(it.text, PRE, wi - 2, nil, S.diagram_source) end)
              emit(indented(list), it.id, "text", it, t, g)
            end
          end
          if open or wfold then
            -- opened: the history unrolls between the header and the latest
            -- narration, which stays where it was
            local child_start = #rows + 1
            for _, it in ipairs(hist) do emit_child(it) end
            S.work_hist_n[g] = #rows - child_start + 1
            anim.fold.clip_range(S, g, rows, S.marks, S.key_first, child_start)
          end
          if open then
            if cur then emit_child(cur) end
            for _, it in ipairs(after) do emit_child(it) end
          else
            -- folded: the header, then the current step, drawn as it is when
            -- opened, on the same guide: its narration and the newest tools it
            -- led to. A new step replaces the old one as a whole
            -- (anim/swap.lua): text is held back until it is whole, since only
            -- then do we know whether it was a narration (a tool followed) or
            -- the answer. Each row knows what it belongs to (own), so the rows
            -- of a step on its way out are still its narration and tools.
            local nxt = t.segs[si + 1]
            local trailing = nxt and nxt.kind == "item" and nxt.item.kind == "text" and nxt.item or nil
            local slot = "step:" .. g
            local out
            local function owned(list, own)
              local r2 = {}
              for i, r in ipairs(list) do
                local c = {}
                for k, v in pairs(r) do c[k] = v end
                c.own = own
                r2[i] = c
              end
              return r2
            end
            if trailing and trailing.live then hold_text = trailing end
            if trailing and not trailing.live then
              -- the answer: the step gives way to it, off the guide
              local shown = anim.swap.key(S, slot)
              if shown and (shown ~= trailing.id or anim.swap.active(S, slot)) then
                local list = cached(table.concat({ "a", trailing.id, w, #trailing.text, S.diagram_epoch }, ":"),
                  function() return md.markdown_rows(trailing.text, PRE, w - 2, nil, S.diagram_source) end)
                out = anim.swap.show(S, slot, trailing.id,
                  owned(list, { key = trailing.id, kind = "text", item = trailing }))
                if anim.swap.active(S, slot) then hold_text = trailing else out = nil end
              end
            else
              local key = cur and cur.id or g
              local step_rows = {}
              if cur then
                local list = cached(table.concat({ "n", cur.id, wi, #cur.text, S.diagram_epoch }, ":"),
                  function() return md.markdown_rows(cur.text, PRE, wi - 2, nil, S.diagram_source) end)
                step_rows = owned(indented(list), { key = cur.id, kind = "text", item = cur, parent = g })
              end
              -- its tools wait for the narration to be in, then fade in one by
              -- one; being part of the step, they fade out with it
              local shown = anim.swap.key(S, slot)
              local swapping = S.anim and S.anim.cfg.enabled
                and ((shown and shown ~= key) or anim.swap.active(S, slot))
              if not swapping then
                local live = ti == #S.turns and S.row_state and S.row_state() and true or false
                local steps = {}
                for _, it in ipairs(after) do
                  if (it.kind == "tool" and not it.ask) or it.kind == "task" then steps[#steps + 1] = it end
                end
                local from = math.max(1, #steps - M.PEEK + 1)
                if from > 1 then
                  local more = ("… %d earlier"):format(from - 1)
                  vim.list_extend(step_rows, owned(indented({ row(more, { { 0, #more, "HellionDim" } }, { pre = PRE }) }),
                    { key = g, kind = "work", parent = g }))
                end
                for i = from, #steps do
                  local it = steps[i]
                  anim.enter.settle(S, it.id) -- (it has the step's own fade in)
                  local list = it.kind == "tool" and tool_rows(it, wi)
                    or cached(table.concat({ "k", it.id, wi }, ":"), function() return render_task(it, wi) end)
                  vim.list_extend(step_rows, anim.work.fade_in(S, it.id, owned(indented(list),
                    { key = it.id, kind = it.kind, item = it, parent = g, body = it.kind == "tool" and tree.SOLID or nil }), live))
                end
              end
              out = anim.swap.show(S, slot, key, step_rows)
            end
            local i = 1
            while out and out[i] do
              local own, part = out[i].own, {}
              while out[i] and out[i].own == own do part[#part + 1] = out[i]; i = i + 1 end
              emit(part, own.key, own.kind, own.item, t, own.parent, own.body)
            end
          end
        end
      end
    end
  end
  for _, it in ipairs(pending) do
    emit(render_queued(S, it, w), it.id, "queued", it, S.turns[#S.turns])
  end
  if S.panel and not S.view then
    emit(render_panel(S.panel, w), "panel", "panel", nil, S.turns[#S.turns])
  end
  -- the agent's state: a dedicated row at the end of the history (status.lua's
  -- row_chunks, drawn on it by the timer in init.lua). Note what live item sits
  -- immediately above it so the status row can become "∴ Thinking" while a
  -- thought streams or omit redundant tool activity text.
  S.tail_live, S.tail_live_id = nil, nil
  local tail = S.marks[#rows]
  if tail and tail.kind == "thought" and tail.item and tail.item.live then
    S.tail_live, S.tail_live_id = "thought", tail.item.id
  elseif tail and tail.kind == "tool" and tail.item and not tail.item.output then
    S.tail_live, S.tail_live_id = "tool", tail.item.id
  end
  if S.row_state and S.row_state() and not S.view then
    emit({ row("", {}, { pre = PRE, working = true }) }, "working", "working", nil, S.turns[#S.turns])
  end
  if #rows == 0 then rows = { row("(nothing yet)", { { 0, 13, "HellionDim" } }, { pre = PRE }) } end
  return rows
end

local function log_jump(what)
  local f = io.open((vim.env.XDG_RUNTIME_DIR or "/tmp") .. "/hellion/jumps.log", "a")
  if f then f:write(os.date("%H:%M:%S "), what, "\n"); f:close() end
end
M.log_jump = log_jump

function M.redraw(S, opts)
  opts = opts or {}
  local lnum, col = unpack(api.nvim_win_get_cursor(S.win))
  local follow = opts.to_end or (not opts.focus and not opts.stay and S.following)
  local m = S.marks[lnum]
  -- (a blank row between items has off -1: the row just before the item)
  local anchor, off = m and m.key, m and m.off or 0
  if opts.focus then anchor, off = opts.focus, 0 end
  local wv = api.nvim_win_call(S.win, vim.fn.winsaveview)
  local top_shift = opts.shift or (lnum - wv.topline)

  local changed = paint(S, build(S))
  if S.spin_draw then S.spin_draw() end -- (in the same pass: the spinner rows never blink)
  if S.replies_draw then S.replies_draw() end

  local total = api.nvim_buf_line_count(S.buf)
  S.ns_gone = S.ns_gone or api.nvim_create_namespace("hellion_gone")
  api.nvim_buf_clear_namespace(S.buf, S.ns_gone, 0, -1)
  local g = S.gone
  if g and not vim.tbl_contains(S.items, g.item) then
    S.gone = nil
    g = nil
  end
  if g then
    for l = 1, total do
      if S.marks[l] and S.marks[l].item == g.item then
        api.nvim_buf_set_extmark(S.buf, S.ns_gone, l - 1, 0, { end_row = total, end_col = 0, hl_group = "HellionLive", priority = 150 })
        break
      end
    end
  end
  -- nothing new to show: the view stays exactly as you have it (a timer's
  -- redraw while you move about must not touch the view)
  if not changed and not opts.to_end and not opts.focus and not opts.shift then return end
  if follow then
    S.jump_line, S.following = total, true
    api.nvim_win_set_cursor(S.win, { total, 0 })
    -- the end of the history a little above the bottom (a quarter of the
    -- window: zz would be half), so what comes next has room to show
    local h = api.nvim_win_get_height(S.win)
    local gap = math.floor(h / 4)
    api.nvim_win_call(S.win, function()
      vim.fn.winrestview({ topline = math.max(1, total - (h - gap) + 1) })
    end)
    return
  end
  local target = lnum
  if anchor and S.key_first[anchor] then
    target = S.key_first[anchor]
    if off < 0 and S.marks[target - 1] and S.marks[target - 1].kind == "gap" then target = target - 1 end
    while off > 0 and S.marks[target + 1] and S.marks[target + 1].key == anchor do
      target, off = target + 1, off - 1
    end
  end
  target = math.max(1, math.min(target, total))
  S.last_redraw = ("from %d anchor %s -> %d (follow %s)"):format(lnum, tostring(anchor), target, tostring(follow))
  if math.abs(target - lnum) > 200 then log_jump("redraw " .. S.last_redraw) end
  local line = api.nvim_buf_get_lines(S.buf, target - 1, target, false)[1] or ""
  api.nvim_win_set_cursor(S.win, { target, math.min(col, #line) })
  api.nvim_win_call(S.win, function() vim.fn.winrestview({ topline = math.max(1, target - top_shift) }) end)
end

return M

-- Markdown that grows. Rows once finished are never laid out again; only the open
-- paragraph or table is.
--
-- A state has text, spans, over by row (see blocks.lua) and n, how many. done: how many
-- of them are final. The look is data.style, by name (blocks.styles); data.base: the
-- highlight of plain text; data.live: more is coming.
local W, inline, colours = require("engine.wrap"), require("engine.inline"), require("engine.code")
local M = {}
local find, sub, match = string.find, string.sub, string.match

M.plain = { text = "EngineText", bold = "EngineBold", italic = "EngineItalic", bold_italic = "EngineBold", code = "EngineCode", link = "EngineLink",
  title = "EngineTitle", bullet = "EngineText", quote = "EngineFaint", rule = "EngineFaint", line = "EngineFaint", block = nil, lang = "EngineFaint" }

local function push(L, row, spans, over)
  local n = L.n + 1
  L.n, L.text[n], L.spans[n], L.over[n] = n, L.indent .. row, spans, over
end

-- `first` before the first row, `rest` before the others: { text, highlight } each
local function wrapped(L, s, first, rest, base, room)
  local spans
  s, spans = inline.read(s, base, L.style, L.open)
  local r, k = W.wrap(s, room - W.width(rest[1])), 1
  for i = 1, #r, 2 do
    local lead = i == 1 and first or rest
    local off = #L.indent + #lead[1]
    local cut = lead[2] and { off - #lead[1] + (lead[3] or 0), off - 1, lead[2] } or {}
    local a, b = r[i] - 1, r[i + 1]
    while k <= #spans and spans[k + 1] <= a do k = k + 3 end
    local j = k
    while j <= #spans and spans[j] < b do
      local n = #cut
      cut[n + 1], cut[n + 2], cut[n + 3] = math.max(spans[j], a) + off - a, math.min(spans[j + 1], b) + off - a, spans[j + 2]
      j = j + 3
    end
    push(L, lead[1] .. sub(s, r[i], r[i + 1]), cut)
  end
end
local NONE = { "" }

local function gap(L) if L.gap then push(L, "") L.gap = false end end
local function want_gap(L) L.gap = L.n > 0 end

-- one row of a block of code, its band to the right edge, a label at its end
local function banded(L, s, hl, label)
  local band, at = L.style.block, #L.indent
  local spans, over = {}, nil
  if band and s ~= "" then spans = { at, at + #s, band } end
  if hl then for k = 1, #hl, 3 do vim.list_extend(spans, { hl[k] + at, hl[k + 1] + at, hl[k + 2] }) end end
  local from, to = W.width(L.indent) + W.width(s), W.width(L.indent) + L.room - W.width(label or "")
  if to > from and band then over = { from, (" "):rep(to - from), band } end
  if label then over = vim.list_extend(over or {}, { to, label, L.style.lang }) end
  push(L, s, spans, over)
end

-- a line of code, in as many rows as it needs
local function code(L, s, hl)
  local p = W.code(s, L.room)
  for i = 1, #p, 2 do
    local a, b, lead = p[i], p[i + 1], i > 1 and "  " or ""
    local part
    if hl and #p > 2 then
      part = {}
      for k = 1, #hl, 3 do
        local x, y = math.max(hl[k], a), math.min(hl[k + 1], b)
        if y > x then vim.list_extend(part, { x - a + #lead, y - a + #lead, hl[k + 2] }) end
      end
    end
    banded(L, lead .. sub(s, a + 1, b), part or hl)
  end
end

local function recolour_fence(L)
  local f = L.fence
  local c = colours(f.body, f.lang)
  local n = L.n
  L.n = f.first
  for i, s in ipairs(f.body) do code(L, s, c[i]) end
  L.n = n
  L.recolour = math.min(L.recolour or math.huge, f.first + 1)
end

local function cells(s)
  local out = {}
  for c in (s:gsub("^%s*|", ""):gsub("|%s*$", "") .. "|"):gmatch("(.-)|") do out[#out + 1] = vim.trim(c) end
  return out
end

-- columns share the room: the narrow ones keep their width, the wide ones wrap
local function table_rows(L, lines)
  local grid, cols = {}, 0
  for _, l in ipairs(lines) do
    if not l:gsub("^%s*|", ""):gsub("|%s*$", ""):find("^[%s:|%-]+$") then
      grid[#grid + 1] = cells(l)
      cols = math.max(cols, #grid[#grid])
    end
  end
  if cols == 0 then return end
  local nat = {}
  for r, row in ipairs(grid) do
    for c = 1, cols do
      local t, spans = inline.read(row[c] or "", r == 1 and L.style.bold or L.style.text, L.style, false)
      row[c] = { t, spans }
      nat[c] = math.max(nat[c] or 1, W.width(t))
    end
  end
  local widths, order, left = {}, {}, L.room - 3 * (cols - 1)
  for c = 1, cols do order[c] = c end
  table.sort(order, function(a, b) if nat[a] ~= nat[b] then return nat[a] < nat[b] end return a < b end)
  for i, c in ipairs(order) do
    widths[c] = math.max(math.min(nat[c], math.floor(left / (cols - i + 1))), math.min(nat[c], 6))
    left = left - widths[c]
  end
  local tall = false
  for r, row in ipairs(grid) do
    for c = 1, cols do
      row[c][3] = W.wrap(row[c][1], widths[c])
      if r > 1 and #row[c][3] > 2 then tall = true end
    end
  end
  local rule = {}
  for c = 1, cols do rule[c] = ("─"):rep(widths[c]) end
  rule = table.concat(rule, "─┼─")
  local at = #L.indent
  for r, row in ipairs(grid) do
    local height = 1
    for c = 1, cols do height = math.max(height, #row[c][3] / 2) end
    for k = 1, height do
      local text, spans = "", {}
      for c = 1, cols do
        local cell, p = row[c], row[c][3]
        local a, b = p[2 * k - 1], p[2 * k]
        local s = a and sub(cell[1], a, b) or ""
        if a then
          for j = 1, #cell[2], 3 do
            local x, y = math.max(cell[2][j], a - 1), math.min(cell[2][j + 1], b)
            if y > x then vim.list_extend(spans, { at + #text + x - a + 1, at + #text + y - a + 1, cell[2][j + 2] }) end
          end
        end
        text = text .. s
        if c < cols then
          text = text .. (" "):rep(widths[c] - W.width(s))
          vim.list_extend(spans, { at + #text + 1, at + #text + 1 + #"│", L.style.line })
          text = text .. " │ "
        end
      end
      push(L, (text:gsub("%s+$", "")), spans)
    end
    if r == 1 or tall and r < #grid then push(L, rule, { at, at + #rule, L.style.line }) end
  end
end

local function close(L) -- the paragraph or table still open
  if L.para then
    gap(L)
    wrapped(L, L.para, NONE, NONE, L.base, L.room)
    L.para = nil
  elseif L.rows then
    want_gap(L) gap(L)
    table_rows(L, L.rows)
    L.rows = nil
  end
end

local function line(L, s)
  local f = L.fence
  if f then
    if find(s, "^%s*" .. f.mark) then
      if f.lang ~= "" and #f.body > 0 then recolour_fence(L) end
      banded(L, "")
      L.fence, L.gap = nil, true
    else
      f.body[#f.body + 1] = s
      code(L, s)
    end
    return
  end
  if L.rows then
    if find(s, "^%s*|") then L.rows[#L.rows + 1] = s return end
    close(L)
  end
  if not find(s, "%S") then
    close(L)
    want_gap(L)
    return
  end
  local mark, lang = match(s, "^%s*(```+)%s*([%w_+-]*)")
  if not mark then mark, lang = match(s, "^%s*(~~~+)%s*([%w_+-]*)") end
  if mark then
    close(L) want_gap(L) gap(L)
    banded(L, "", nil, lang ~= "" and lang .. " " or nil)
    L.fence = { mark = mark, lang = lang, body = {}, first = L.n }
    return
  end
  local title = match(s, "^#+%s+(.*)$")
  if title then
    close(L) want_gap(L) gap(L)
    return wrapped(L, title, NONE, NONE, L.style.title, L.room)
  end
  if find(s, "^%s*[-*_]%s*[-*_]%s*[-*_][-*_%s]*$") then
    close(L) want_gap(L) gap(L)
    local t = ("─"):rep(L.room)
    return push(L, t, { #L.indent, #L.indent + #t, L.style.rule })
  end
  if find(s, "^%s*|") then
    close(L)
    L.rows = { s }
    return
  end
  local quoted = match(s, "^%s*>%s?(.*)$")
  if quoted then
    close(L) gap(L)
    local bar = { "▏ ", L.style.quote }
    return wrapped(L, quoted, bar, bar, L.style.quote, L.room)
  end
  local ind, bullet, item = match(s, "^(%s*)([-*+])%s+(.*)$")
  if not ind then ind, bullet, item = match(s, "^(%s*)(%d+[.)])%s+(.*)$") end
  if ind then
    close(L) gap(L)
    local lead = (" "):rep(math.floor(#ind / 2) * 2)
    local first = lead .. (find(bullet, "^%d") and bullet or "•") .. " "
    return wrapped(L, item, { first, L.style.bullet, #lead }, { (" "):rep(W.width(first)) }, L.base, L.room)
  end
  if L.para then L.para = L.para .. " " .. s else L.para = match(s, "^%s*(.*)$") end
end

function M.new(width, indent, data, styles)
  local style = data and data.style and styles and styles[data.style] or M.plain
  return { room = math.max(1, width - W.width(indent) - (data and data.margin or 0)), indent = indent, style = style, base = data and data.base or style.text,
    live = data and data.live, text = {}, spans = {}, over = {}, n = 0, done = 0, tail = "", gap = false }
end

local BIG = 80 -- lines of code beyond which colours wait for the block's end

-- More text. Returns the first row that may differ; L.recolour: one before it whose colours do.
function M.feed(L, s)
  local from = L.done + 1
  for i = L.n, from, -1 do L.text[i], L.spans[i], L.over[i] = nil, nil, nil end
  L.n, L.gap, L.para, L.rows, L.recolour = L.done, L.gap0 or false, L.para0, L.rows0, nil
  L.open = false
  local all, i, lines = L.tail .. s, 1, 0
  while true do
    local e = find(all, "\n", i, true)
    if not e then break end
    line(L, sub(all, i, e - 1))
    i, lines = e + 1, lines + 1
  end
  L.tail = sub(all, i)
  local f = L.fence
  if f and lines > 0 and f.lang ~= "" and #f.body > 0 and (#f.body <= BIG or not L.live) then recolour_fence(L) end
  -- all up to here is final, but for a paragraph or table still open
  L.done, L.gap0, L.para0, L.rows0 = L.n, L.gap, L.para, L.rows
  L.open = L.live
  local t = L.tail
  if L.rows then L.rows = vim.list_slice(L.rows) end
  if f then
    -- (a last line without its end: the closing mark isn't code, nor what may become one)
    local closes = find(t, "^%s*" .. f.mark) or L.live and find(t, "^%s*[`~]+$")
    if t ~= "" and not closes then
      code(L, t)
      if not L.live and f.lang ~= "" then f.body[#f.body + 1] = t recolour_fence(L) f.body[#f.body] = nil end
    end
    banded(L, "")
  elseif t ~= "" then
    -- (half a mark says nothing yet)
    if not (L.live and find(t, "^%s*[`~#>|*+_-]*%s*$")) then line(L, t) end
    if L.fence then banded(L, "") L.fence = nil end
  end
  close(L)
  return from
end

return M

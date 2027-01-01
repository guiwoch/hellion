-- Markdown that grows. Rows once finished are never laid out again; only the open
-- paragraph or table is.
--
-- A state has text, spans, over, lead, join by row (see blocks.lua) and n, how many. done: how many
-- of them are final. The look is data.style, by name (blocks.styles); data.base: the
-- highlight of plain text; data.live: more is coming.
local W, R, inline, colours = require("engine.wrap"), require("engine.row"), require("engine.inline"), require("engine.code")
local M = {}
local find, sub, match = string.find, string.sub, string.match

M.plain = { text = "EngineText", bold = "EngineBold", italic = "EngineItalic", bold_italic = "EngineBold", code = "EngineCode", link = "EngineLink",
  title = "EngineTitle", bullet = "EngineText", quote = "EngineFaint", rule = "EngineFaint", line = "EngineFaint", block = nil, lang = "EngineFaint",
  -- the signs: of a list, beside a quote, a rule's, between a table's columns and where its lines cross; further: cells a line of code goes in when it goes on
  signs = { bullet = "-", quote = "| ", rule = "-", column = " | ", cross = "-+-" }, further = 0 }

local function push(L, row, spans, over, lead, join)
  local n = L.n + 1
  L.n, L.text[n], L.spans[n], L.over[n], L.lead[n], L.join[n] = n, row, spans, over, lead, join
end

-- `first` before the first row, `rest` before the others: { text, highlight } each. bar: drawn in the margin of all
local function wrapped(L, s, first, rest, base, room, bar)
  local spans
  s, spans = inline.read(s, base, L.style, L.open)
  local r, k = W.wrap(s, room - W.width(rest[1])), 1
  for i = 1, #r, 2 do
    local lead = i == 1 and first or rest
    local off = #lead[1]
    local cut = lead[2] and { off - #lead[1] + (lead[3] or 0), off - 1, lead[2] } or {}
    local a, b = r[i] - 1, r[i + 1]
    while k <= #spans and spans[k + 1] <= a do k = k + 3 end -- (a long text has many)
    local j = k
    while j <= #spans and spans[j] < b do
      local n = #cut
      cut[n + 1], cut[n + 2], cut[n + 3] = math.max(spans[j], a) + off - a, math.min(spans[j + 1], b) + off - a, spans[j + 2]
      j = j + 3
    end
    push(L, lead[1] .. sub(s, r[i], r[i + 1]), cut, bar and { L.indent, bar, base }, bar and W.width(bar), i > 1 and R.join(sub(s, r[i - 1] + 1, r[i] - 1), off) or nil)
  end
end
local NONE = { "" }

local function gap(L) if L.gap then push(L, "") L.gap = false end end
local function want_gap(L) L.gap = L.n > 0 end

-- one row of a block of code, its band to the right edge, a label at its end
local function banded(L, s, hl, label, join)
  local band = L.style.block
  local spans = band and s ~= "" and { 0, #s, band } or {}
  if hl then vim.list_extend(spans, hl) end
  push(L, s, spans, R.edge(L.indent + W.width(s), L.indent + L.room, band, label and { { label, L.style.lang } }), nil, join)
end

-- a line of code, in as many rows as it needs
local function code(L, s, hl)
  local further = L.style.further or 0
  local p = W.code(s, L.room, further)
  for i = 1, #p, 2 do
    local lead = i > 1 and (" "):rep(further) or ""
    banded(L, lead .. sub(s, p[i] + 1, p[i + 1]), hl and #p > 2 and R.cut(hl, p[i], p[i + 1], #lead, {}) or hl, nil, i > 1 and R.join("", #lead) or nil)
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
  local inner = s:gsub("^%s*|", ""):gsub("|%s*$", "")
  local out, cur, code_on, i, n = {}, {}, false, 1, #inner
  while i <= n do
    local c = sub(inner, i, i)
    if c == "\\" and i < n and sub(inner, i + 1, i + 1) == "|" then cur[#cur + 1] = "|" i = i + 2
    elseif c == "`" then code_on = not code_on cur[#cur + 1] = c i = i + 1
    elseif c == "|" and not code_on then out[#out + 1] = vim.trim(table.concat(cur)) cur = {} i = i + 1
    else cur[#cur + 1] = c i = i + 1 end
  end
  out[#out + 1] = vim.trim(table.concat(cur))
  return out
end

-- columns share the room: the narrow ones keep their width, the wide ones wrap
local function table_rows(L, lines)
  local signs = L.style.signs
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
  local widths, order, left = {}, {}, L.room - W.width(signs.column) * (cols - 1)
  for c = 1, cols do order[c] = c end
  table.sort(order, function(a, b) if nat[a] ~= nat[b] then return nat[a] < nat[b] end return a < b end)
  for i, c in ipairs(order) do
    local share = math.max(1, math.floor(left / (cols - i + 1)))
    widths[c] = math.min(nat[c], math.max(share, math.min(6, share)))
    left = left - widths[c]
  end
  local tall = false
  for r, row in ipairs(grid) do
    for c = 1, cols do
      row[c][3] = W.wrap(row[c][1], widths[c])
      if r > 1 and #row[c][3] > 2 then tall = true end
    end
  end
  local rule, rw = {}, math.max(1, W.width(signs.rule))
  for c = 1, cols do rule[c] = signs.rule:rep(math.max(1, math.floor(widths[c] / rw))) end
  rule = table.concat(rule, signs.cross)
  for r, row in ipairs(grid) do
    local height = 1
    for c = 1, cols do height = math.max(height, #row[c][3] / 2) end
    for k = 1, height do
      local text, spans = "", {}
      for c = 1, cols do
        local cell, p = row[c], row[c][3]
        local a, b = p[2 * k - 1], p[2 * k]
        local s = a and sub(cell[1], a, b) or ""
        if a then R.cut(cell[2], a - 1, b, #text, spans) end
        text = text .. s
        if c < cols then
          text = text .. (" "):rep(widths[c] - W.width(s))
          vim.list_extend(spans, { #text, #text + #signs.column, L.style.line })
          text = text .. signs.column
        end
      end
      local trimmed = (text:gsub("%s+$", ""))
      for i = #spans - 2, 1, -3 do
        if spans[i] >= #trimmed then table.remove(spans, i + 2) table.remove(spans, i + 1) table.remove(spans, i)
        elseif spans[i + 1] > #trimmed then spans[i + 1] = #trimmed end
      end
      push(L, trimmed, spans)
    end
    if r == 1 or tall and r < #grid then push(L, rule, { 0, #rule, L.style.line }) end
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
  s = s:gsub("\r$", "")
  local f = L.fence
  if f then
    if find(s, "^%s*" .. f.mark .. "+%s*$") then
      if f.lang ~= "" and #f.body > 0 then recolour_fence(L) end
      banded(L, "", nil, nil, R.NOT)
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
    banded(L, "", nil, lang ~= "" and lang .. " " or nil, R.NOT)
    L.fence = { mark = mark, lang = lang, body = {}, first = L.n }
    return
  end
  local title = match(s, "^#+%s+(.*)$")
  if title then
    close(L) want_gap(L) gap(L)
    return wrapped(L, title, NONE, NONE, L.style.title, L.room)
  end
  local rc = match(s, "^%s*([-*_])%s*%1%s*%1[%s%-*_]*$")
  if rc and not find(s, "[^%s" .. (rc == "-" and "%-" or rc) .. "]") then
    close(L) want_gap(L) gap(L)
    local t = L.style.signs.rule:rep(math.max(1, math.floor(L.room / math.max(1, W.width(L.style.signs.rule)))))
    return push(L, t, { 0, #t, L.style.rule })
  end
  if find(s, "^%s*|") then
    close(L)
    L.rows = { s }
    return
  end
  local quoted = match(s, "^%s*>%s?(.*)$")
  if quoted then
    close(L) gap(L)
    return wrapped(L, quoted, NONE, NONE, L.style.quote, L.room - W.width(L.style.signs.quote), L.style.signs.quote)
  end
  local ind, bullet, item = match(s, "^(%s*)([-*+])%s+(.*)$")
  if not ind then ind, bullet, item = match(s, "^(%s*)(%d+[.)])%s+(.*)$") end
  if ind then
    close(L) gap(L)
    local lead = (" "):rep(math.floor(#ind / 2) * 2)
    local first = lead .. (find(bullet, "^%d") and bullet or L.style.signs.bullet) .. " "
    return wrapped(L, item, { first, L.style.bullet, #lead }, { (" "):rep(W.width(first)) }, L.base, L.room)
  end
  local trimmed = match(s, "^%s*(.*)$")
  if L.para then L.para = L.para .. " " .. trimmed else L.para = trimmed end
end

function M.new(width, indent, data, styles)
  local style = data and data.style and styles and styles[data.style] or M.plain
  return { room = math.max(1, width - indent - (data and data.margin or 0)), indent = indent, style = style, base = data and data.base or style.text,
    live = data and data.live, text = {}, spans = {}, over = {}, lead = {}, join = {}, n = 0, done = 0, tail = "", gap = false }
end

local BIG = 80 -- lines of code beyond which colours wait for the block's end

-- More text. Returns the first row that may differ; L.recolour: one before it whose colours do.
function M.feed(L, s)
  local from = L.done + 1
  for i = L.n, from, -1 do L.text[i], L.spans[i], L.over[i], L.lead[i], L.join[i] = nil, nil, nil, nil, nil end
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
  local t = L.tail
  local closes = f and (find(t, "^%s*" .. f.mark .. "+%s*$") or L.live and find(t, "^%s*" .. sub(f.mark, 1, 1) .. "+$"))
  local tail_recolour = f and t ~= "" and not closes and not L.live and f.lang ~= "" and (#f.body <= BIG or from == 1)
  if f and f.lang ~= "" and #f.body > 0 and not tail_recolour and (closes or (lines > 0 and (#f.body <= BIG or (not L.live and from == 1)))) then recolour_fence(L) end
  -- all up to here is final, but for a paragraph or table still open
  L.done, L.gap0, L.para0, L.rows0 = L.n, L.gap, L.para, L.rows
  L.open = L.live
  if L.rows then L.rows = vim.list_slice(L.rows) end
  if f then
    -- (a last line without its end: the closing mark isn't code, nor what may become one)
    if t ~= "" and not closes then
      code(L, t)
      if tail_recolour then f.body[#f.body + 1] = t recolour_fence(L) f.body[#f.body] = nil end
    end
    banded(L, "", nil, nil, R.NOT)
  elseif t ~= "" then
    -- (half a mark says nothing yet)
    if not (L.live and find(t, "^%s*[`~#>|*+_-]*%s*$")) then line(L, t) end
    if L.fence then banded(L, "", nil, nil, R.NOT) L.fence = nil end
  end
  close(L)
  return from
end

return M

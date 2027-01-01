-- Kinds of content. A kind is one of
--   function(data, text, width, indent) -> rows, spans, over, lead, join, marks      laid out whole
--   { new = f(width, indent, data, styles), feed = f(state, text) }   grows; a state has text, spans, over, n
-- rows: strings: what gets copied. spans[i]: { from, to, highlight, … } in bytes, 0-based, or nil.
-- over[i]: { column, text, highlight, … }, drawn over the row and beyond its end, never copied. For a highlight,
-- { beat, argument, rest = highlight }: as time has it (motion.beats).
-- A row's margin is not in it: no cursor gets there. It is `indent` cells wide, and lead[i] more when given; what is
-- seen in it is drawn by `over`, whose columns count from the window's edge.
-- join[i]: row i goes on from the one before (B.join): they are copied as one line; or is not copied at all (B.NOT).
-- marks[i]: anything the kind wants known of that row: a key pressed there tells it.
local W, R = require("engine.wrap"), require("engine.row")
local B = { kinds = {}, styles = {} } -- (styles: name -> how markdown looks, see markdown.lua)
B.kinds.markdown = require("engine.markdown")

-- for whoever writes a kind (see wrap.lua and row.lua)
B.cut, B.edge, B.join, B.NOT = R.cut, R.edge, R.join, R.NOT
B.wrap, B.wrap_code, B.width, B.inline, B.colours = W.wrap, W.code, W.width, require("engine.inline").read, require("engine.code")

function B.add(name, kind) B.kinds[name] = kind end

-- the longest start of s that fits, with "…" when something is cut
function B.fit(s, room)
  if W.width(s) <= room then return s end
  if room < 1 then return "" end
  local lo, hi = 0, vim.fn.strchars(s)
  while lo < hi do
    local mid = math.ceil((lo + hi) / 2)
    if W.width(vim.fn.strcharpart(s, 0, mid)) <= room - 1 then lo = mid else hi = mid - 1 end
  end
  while lo > 0 and W.width(vim.fn.strcharpart(s, lo, 1)) == 0 do lo = lo - 1 end
  return vim.fn.strcharpart(s, 0, lo) .. "…"
end

-- One row. data:
--   parts   { { text, highlight (or none), cut = true, fill = true, least = n } }, or text with hl. The part with `cut` gives
--           way when it is tight (and goes when fewer than `least` cells are left); `fill` repeats to the edge
--           `beat` = { name, argument }: that part is drawn by time (motion.beats)
--   light   true: nothing of it is text: the cursor finds an empty row, and nothing is copied
--   after   { text, highlight, beat }: drawn after the row, no part of it
--   right   text, or parts, at the right edge; the first to leave when it is tight
--   band    { highlight, from }: behind the row from byte `from` to the edge
--   margin  cells left free at the right
B.kinds.line = function(data, text, width, indent)
  local edge = width - (data.margin or 0)
  local parts = data.parts or { { text, data.hl or "EngineText", cut = true } }
  local right, rw = data.right, 0
  if type(right) == "string" then right = { { right, "EngineFaint" } } end
  for _, p in ipairs(right or {}) do rw = rw + W.width(p[1]) end
  if rw + 12 > edge - indent then right, rw = nil, 0 end
  local room = edge - indent - (right and rw + 1 or 0)
  for _, p in ipairs(parts) do if not p.cut and not p.fill then room = room - W.width(p[1]) end end
  local row, spans, over = "", {}, nil
  if data.band then spans = { data.band[2] or 0, 0, data.band[1] } end
  for _, p in ipairs(parts) do
    local s = p[1]:gsub("\n", " ")
    if p.cut then s = room >= (p.least or 1) and B.fit(s, room) or "" room = room - W.width(s)
    elseif p.fill then local sw = math.max(1, W.width(s)) local n = math.floor(room / sw) s = n > 0 and s:rep(math.max(math.min(3, n), n)) or "" room = room - W.width(s) end
    if s ~= "" then
      local hl = p[2] or "EngineText"
      if data.light then over = vim.list_extend(over or {}, { indent + W.width(row), s, p.beat and { p.beat[1], p.beat[2], rest = hl } or hl })
      elseif p.beat then over = vim.list_extend(over or {}, { indent + W.width(row), s, { p.beat[1], p.beat[2], rest = hl } }) end
      if p[2] then vim.list_extend(spans, { #row, #row + #s, p[2] }) end
      row = row .. s
    end
  end
  local a = data.after
  if a then
    local atxt = a[1]:gsub("\n", " ")
    if atxt ~= "" and indent + W.width(row) + W.width(atxt) <= edge - (right and rw + 1 or 0) then
      local ahl = a[2] or "EngineText"
      over = vim.list_extend(over or {}, { indent + W.width(row), atxt, a.beat and { a.beat[1], a.beat[2], rest = ahl } or ahl })
    end
  end
  if data.light then
    over = R.edge(indent + W.width(row), edge, data.band and data.band[1], right, over)
    return { "" }, { {} }, over and { over }, nil, { B.NOT }
  end
  if data.band then spans[2] = #row end
  over = R.edge(indent + W.width(row), edge, data.band and data.band[1], right, over)
  return { row }, { spans }, over and { over }
end

-- Plain text in several colours, wrapped. data: parts { { text, highlight } }, or text with hl; hang: cells the rows
-- after the first begin further in; margin: cells left free at the right
B.kinds.text = function(data, text, width, indent)
  local s, all = "", {}
  for _, p in ipairs(data.parts or { { text, data.hl or "EngineText" } }) do
    if p[1] ~= "" then
      if p[2] then vim.list_extend(all, { #s, #s + #p[1], p[2] }) end
      s = s .. p[1]
    end
  end
  s = s:gsub("\n", " ")
  local hang, room, rows, spans, join = data.hang or 0, width - indent - (data.margin or 0), {}, {}, {}
  local p = W.wrap(s, math.max(1, room))
  if hang > 0 and #p > 2 then -- (the others are narrower)
    local from = p[3] - 1
    local q = W.wrap(s:sub(from + 1), math.max(1, room - hang))
    for i = 1, #q do q[i] = q[i] + from end
    p = vim.list_extend({ p[1], p[2] }, q)
  end
  for i = 1, #p, 2 do
    local lead = i > 1 and (" "):rep(hang) or ""
    rows[#rows + 1] = lead .. s:sub(p[i], p[i + 1])
    spans[#rows] = R.cut(all, p[i] - 1, p[i + 1], #lead, {})
    join[#rows] = i > 1 and R.join(s:sub(p[i - 1] + 1, p[i] - 1), #lead) or nil
  end
  return rows, spans, nil, nil, join
end

-- markdown with something at the left of every row: band = { text, highlight }
B.kinds.quote = function(data, text, width, indent)
  local md, band = B.kinds.markdown, data.band or { "" }
  local w = W.width(band[1])
  local L = md.new(width, indent + w, data, B.styles)
  md.feed(L, text .. "\n")
  if L.n == 0 then L.n, L.text[1], L.spans[1] = 1, "", {} end
  for i = 1, L.n do
    L.lead[i] = w + (L.lead[i] or 0)
    if band[1] ~= "" then L.over[i] = vim.list_extend({ indent, band[1], band[2] or "EngineText" }, L.over[i] or {}) end
  end
  return L.text, L.spans, L.over, L.lead, L.join
end

local function rows(colour)
  return function(_, text)
    local out, spans, n = {}, {}, 0
    local src = text == "" and "\n" or (text:sub(-1) == "\n" and text or text .. "\n")
    for l in src:gmatch("(.-)\n") do
      n = n + 1
      l = l:gsub("\r$", ""):gsub("\t", "  ")
      out[n] = l
      local hl = colour(l)
      if hl then spans[n] = { 0, #l, hl } end
    end
    return out, spans
  end
end
B.kinds.code = rows(function() return "EngineBlock" end)
B.kinds.diff = rows(function(l) local c = l:sub(1, 1) return c == "+" and "EngineAdded" or c == "-" and "EngineRemoved" or nil end)

-- lays out one node. A kind that fails says so in its own place, and nowhere else.
function B.layout(n, text, width)
  local kind, indent = B.kinds[n.kind], n.indent
  local function run()
    if not kind then error("no such kind", 0) end
    if type(kind) == "table" then
      local L = kind.new(width, indent, n.data, B.styles)
      kind.feed(L, text)
      for i = 1, L.n do if L.text[i]:find("\n", 1, true) then error("a row with a line break", 0) end end
      return L
    end
    local t, s, o, lead, join, marks = kind(n.data, text, width, indent)
    for i = 1, #t do if t[i]:find("\n", 1, true) then error("a row with a line break", 0) end end
    return { text = t, spans = s or {}, over = o or {}, lead = lead, join = join, marks = marks, n = #t }
  end
  local ok, L = pcall(run)
  if not ok then
    local s = ("(can't show %s: %s)"):format(tostring(n.kind), tostring(L):gsub("\n.*", ""))
    L = { text = { s }, spans = { { 0, #s, "EngineError" } }, over = {}, n = 1, failed = true }
  end
  L.w, L.indent = width, indent
  return L
end

-- how many cells stand before a row's text
function B.margin(L, i) return L.indent + (L.lead and L.lead[i] or 0) end

return B

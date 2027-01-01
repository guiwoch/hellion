-- Kinds of content. A kind is one of
--   function(data, text, width, indent) -> rows, spans, over      laid out whole
--   { new = f(width, indent, data, styles), feed = f(state, text) }   grows; a state has text, spans, over, n
-- rows: strings: what gets copied. spans[i]: { from, to, highlight, … } in bytes, 0-based, or nil.
-- over[i]: { column, text, highlight, … }, drawn over the row and beyond its end, never copied.
local W = require("engine.wrap")
local B = { kinds = {}, styles = {} } -- (styles: name -> how markdown looks, see markdown.lua)
B.kinds.markdown = require("engine.markdown")

-- for whoever writes a kind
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
  return vim.fn.strcharpart(s, 0, lo) .. "…"
end

-- One row. data:
--   parts   { { text, highlight, cut = true, fill = true, least = n } }, or text with hl. The part with `cut` gives
--           way when it is tight (and goes when fewer than `least` cells are left); `fill` repeats to the edge
--   right   text, or parts, at the right edge; the first to leave when it is tight
--   band    { highlight, from }: behind the row from byte `from` to the edge
--   margin  cells left free at the right
B.kinds.line = function(data, text, width, indent)
  local edge = width - (data.margin or 0)
  local parts = data.parts or { { text, data.hl or "EngineText", cut = true } }
  local right, rw = data.right, 0
  if type(right) == "string" then right = { { right, "EngineFaint" } } end
  for _, p in ipairs(right or {}) do rw = rw + W.width(p[1]) end
  if rw + 12 > edge - #indent then right, rw = nil, 0 end
  local room = edge - #indent - (right and rw + 1 or 0)
  for _, p in ipairs(parts) do if not p.cut and not p.fill then room = room - W.width(p[1]) end end
  local row, spans, over = indent, {}, {}
  if data.band then spans = { #indent + (data.band[2] or 0), 0, data.band[1] } end
  for _, p in ipairs(parts) do
    local s = p[1]:gsub("\n", " ")
    if p.cut then s = room >= (p.least or 1) and B.fit(s, room) or "" elseif p.fill then s = s:rep(math.max(3, room)) end
    if s ~= "" then
      vim.list_extend(spans, { #row, #row + #s, p[2] })
      row = row .. s
    end
  end
  local at = W.width(row)
  if data.band then
    spans[2] = #row
    if edge - rw > at then over = { at, (" "):rep(edge - rw - at), data.band[1] } end
  end
  at = edge - rw
  for _, p in ipairs(right or {}) do
    vim.list_extend(over, { at, p[1], p[2] })
    at = at + W.width(p[1])
  end
  return { row }, { spans }, #over > 0 and { over } or nil
end

-- markdown with something at the left of every row: band = { text, highlight }
B.kinds.quote = function(data, text, width, indent)
  local md, band = B.kinds.markdown, data.band or { "" }
  local L = md.new(width, indent .. band[1], data, B.styles)
  md.feed(L, text .. "\n")
  if band[2] then
    for i = 1, L.n do L.spans[i] = vim.list_extend({ #indent, #indent + #band[1], band[2] }, L.spans[i] or {}) end
  end
  return L.text, L.spans, L.over
end

local function rows(colour)
  return function(data, text, width, indent)
    local out, spans, n = {}, {}, 0
    for l in (text .. "\n"):gmatch("(.-)\n") do
      n = n + 1
      l = l:gsub("\t", "  ")
      out[n] = indent .. l
      local hl = colour(l)
      if hl then spans[n] = { #indent, #indent + #l, hl } end
    end
    return out, spans
  end
end
B.kinds.code = rows(function() return "EngineBlock" end)
B.kinds.diff = rows(function(l) local c = l:sub(1, 1) return c == "+" and "EngineAdded" or c == "-" and "EngineRemoved" or nil end)

-- lays out one node. A kind that fails says so in its own place, and nowhere else.
function B.layout(n, text, width)
  local kind, indent = B.kinds[n.kind], (" "):rep(n.indent)
  local function run()
    if not kind then error("no such kind", 0) end
    if type(kind) == "table" then
      local L = kind.new(width, indent, n.data, B.styles)
      kind.feed(L, text)
      return L
    end
    local t, s, o = kind(n.data, text, width, indent)
    for i = 1, #t do if t[i]:find("\n", 1, true) then error("a row with a line break", 0) end end
    return { text = t, spans = s or {}, over = o or {}, n = #t }
  end
  local ok, L = pcall(run)
  if not ok then
    local s = indent .. ("(can't show %s: %s)"):format(tostring(n.kind), tostring(L):gsub("\n.*", ""))
    L = { text = { s }, spans = { { #indent, #s, "EngineError" } }, over = {}, n = 1, failed = true }
  end
  L.w = width
  return L
end

return B

-- Kinds of content. A kind is one of
--   function(data, text, width, indent) -> rows, spans     laid out whole
--   { new = f(width, indent, data), feed = f(state, text) } grows; a state has text, spans, n
-- rows: strings. spans[i]: { from, to, highlight, … } in bytes, 0-based, or nil.
local W = require("engine.wrap")
local B = { kinds = {} }
B.kinds.markdown = require("engine.markdown")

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

-- one row; `right` goes to the right edge, and is the first to leave when it's tight
B.kinds.line = function(data, text, width, indent)
  local room = width - #indent
  local right = data.right and W.width(data.right) + 12 <= room and data.right or nil
  local s = B.fit(text:gsub("\n", " "), room - (right and W.width(right) + 1 or 0))
  local spans = { #indent, #indent + #s, data.hl or "EngineText" }
  local row = indent .. s
  if right then
    row = row .. (" "):rep(room - W.width(s) - W.width(right))
    vim.list_extend(spans, { #row, #row + #right, "EngineFaint" })
    row = row .. right
  end
  return { row }, { spans }
end

-- markdown with something at the left of every row: band = { text, highlight }
B.kinds.quote = function(data, text, width, indent)
  local md, band = B.kinds.markdown, data.band or { "" }
  local L = md.new(width, indent .. band[1])
  md.feed(L, text .. "\n")
  if band[2] then
    for i = 1, L.n do L.spans[i] = vim.list_extend({ #indent, #indent + #band[1], band[2] }, L.spans[i] or {}) end
  end
  return L.text, L.spans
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
      local L = kind.new(width, indent, n.data)
      kind.feed(L, text)
      return L
    end
    local t, s = kind(n.data, text, width, indent)
    for i = 1, #t do if t[i]:find("\n", 1, true) then error("a row with a line break", 0) end end
    return { text = t, spans = s or {}, n = #t }
  end
  local ok, L = pcall(run)
  if not ok then
    local s = indent .. ("(can't show %s: %s)"):format(tostring(n.kind), tostring(L):gsub("\n.*", ""))
    L = { text = { s }, spans = { { #indent, #s, "EngineError" } }, n = 1, failed = true }
  end
  L.w = width
  return L
end

return B

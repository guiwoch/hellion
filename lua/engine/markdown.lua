-- Markdown that grows. Rows once finished are never laid out again; only the open paragraph is.
-- text[i]: the row. spans[i]: { from, to, hl, … } in bytes, 0-based, or nil.
local W = require("engine.wrap")
local M = {}
local find, sub, match = string.find, string.sub, string.match

-- a star inside a word (2*3) is a star
local function opens(s, a) return a == 1 or not find(s, "^[%w\128-\255]", a - 1) end

-- `code` **bold** *it* [text](url): the text without the marks, and its spans
local function inline(s)
  if not find(s, "[`*%[]") then return s, nil end
  local out, spans, at, i = {}, {}, 0, 1
  local function put(t, hl)
    if t == "" then return end
    if hl then spans[#spans + 1] = at spans[#spans + 1] = at + #t spans[#spans + 1] = hl end
    out[#out + 1] = t
    at = at + #t
  end
  while true do
    local a = find(s, "[`*%[]", i)
    if not a then put(sub(s, i)) break end
    put(sub(s, i, a - 1))
    local c = sub(s, a, a)
    local _, e, t
    if c == "`" then _, e, t = find(s, "^`([^`]+)`", a) if e then put(t, "EngineCode") end
    elseif c == "[" then _, e, t = find(s, "^%[([^%]]+)%]%([^)]+%)", a) if e then put(t, "EngineLink") end
    elseif opens(s, a) then
      _, e, t = find(s, "^%*%*(.-)%*%*", a)
      if e and t ~= "" then put(t, "EngineBold")
      else e = nil _, e, t = find(s, "^%*([^%s*][^*]*)%*", a) if e then put(t, "EngineItalic") end end
    end
    if e then i = e + 1 else put(c) i = a + 1 end
  end
  return table.concat(out), #spans > 0 and spans or nil
end

-- the end of a text still arriving: a mark begun counts as closed, half a mark isn't shown
local function closed(s)
  local i, open = 1, nil
  while true do
    local a = find(s, "[`*%[]", i)
    if not a then break end
    local c, two = sub(s, a, a), sub(s, a, a + 1) == "**"
    if open then
      if open == "`" and c == "`" or open == "**" and two or open == "*" and c == "*" and not two then i, open = a + #open, nil else i = a + 1 end
    elseif c == "[" then
      local _, e = find(s, "^%[[^%]]*%]%([^)]*%)", a)
      if not e then
        local label = match(s, "^%[([^%]]*)$", a) or match(s, "^%[([^%]]*)%]$", a) or match(s, "^%[([^%]]*)%]%([^)]*$", a)
        if label then return sub(s, 1, a - 1) .. (label ~= "" and "[" .. label .. "](.)" or "") end
      end
      i = (e or a) + 1
    elseif c == "*" and not opens(s, a) then i = a + (two and 2 or 1)
    else
      open = two and "**" or c
      i = a + #open
      if c == "*" and not two and find(s, "^%s", i) then open = nil end
      if i > #s then return sub(s, 1, a - 1) end
    end
  end
  if not open then return s end
  if open == "**" and sub(s, -1) == "*" then s = sub(s, 1, -2) end
  return s .. open
end

local function para(L, s, first, rest, hl)
  local spans
  s, spans = inline(s)
  if hl then spans = { 0, #s, hl } end
  local r = W.wrap(s, L.width - W.width(L.indent) - W.width(rest))
  local k = 1
  for i = 1, #r, 2 do
    local n = L.n + 1
    L.n = n
    local lead = L.indent .. (i == 1 and first or rest)
    L.text[n] = lead .. sub(s, r[i], r[i + 1])
    local cut
    if spans then
      local a, b, off = r[i] - 1, r[i + 1], #lead - r[i] + 1
      while k <= #spans and spans[k + 1] <= a do k = k + 3 end
      local j = k
      while j <= #spans and spans[j] < b do
        cut = cut or {}
        cut[#cut + 1] = math.max(spans[j], a) + off
        cut[#cut + 1] = math.min(spans[j + 1], b) + off
        cut[#cut + 1] = spans[j + 2]
        j = j + 3
      end
    end
    L.spans[n] = cut
  end
end

local function plain(L, s, hl)
  local n = L.n + 1
  L.n = n
  L.text[n] = L.indent .. s
  L.spans[n] = hl and { #L.indent, #L.indent + #s, hl } or nil
end

local function gap(L) if L.gap then plain(L, "") L.gap = false end end

local function close_para(L)
  local p = L.para
  if p then gap(L) para(L, p.s, p.first, p.rest, p.hl) L.para = nil end
end

-- one whole line
local function line(L, s)
  if L.fence then
    if find(s, "^%s*```%s*$") then L.fence = nil L.gap = true else plain(L, "  " .. s:gsub("\t", "  "), "EngineBlock") end
    return
  end
  if find(s, "^%s*$") then close_para(L) L.gap = L.n > 0 return end
  local lang = match(s, "^%s*```(.*)$")
  if lang then close_para(L) gap(L) L.fence = true plain(L, "  " .. lang, "EngineFaint") return end
  local h = match(s, "^#+%s+(.*)$")
  if h then close_para(L) L.gap = L.gap or L.n > 0 L.para = { s = h, first = "", rest = "", hl = "EngineTitle" } close_para(L) L.gap = true return end
  local ind, mark, item = match(s, "^(%s*)([-*])%s+(.*)$")
  if not ind then ind, mark, item = match(s, "^(%s*)(%d+%.)%s+(.*)$") end
  if ind then
    close_para(L)
    local first = ind .. (find(mark, "%d") and mark or "•") .. " "
    L.para = { s = item, first = first, rest = (" "):rep(W.width(first)) }
    return
  end
  s = s:gsub("^%s+", "")
  if L.para then L.para.s = L.para.s .. " " .. s else L.para = { s = s, first = "", rest = "" } end
end

function M.new(width, indent)
  return { width = width, indent = indent, text = {}, spans = {}, n = 0, done = 0, tail = "", gap = false }
end

-- more text. Returns the first row that may differ.
function M.feed(L, s)
  local from = L.done + 1
  for i = L.n, L.done + 1, -1 do L.text[i], L.spans[i] = nil, nil end
  L.n, L.gap = L.done, L.gap0 or false
  L.para = L.para0
  local all, i = L.tail .. s, 1
  while true do
    local e = find(all, "\n", i, true)
    if not e then break end
    line(L, sub(all, i, e - 1))
    i = e + 1
  end
  L.tail = sub(all, i)
  -- all up to here is final, but for the paragraph still open
  L.done, L.gap0, L.para0 = L.n, L.gap, L.para
  if L.para or L.tail ~= "" then
    local fence = L.fence
    if L.para then L.para = { s = L.para.s, first = L.para.first, rest = L.para.rest, hl = L.para.hl } end
    if L.tail ~= "" and not (find(L.tail, "^%s*`+%a*$")) then line(L, L.tail) end
    if L.para then L.para.s = closed(L.para.s) end
    close_para(L)
    L.fence = fence
  end
  return from
end

return M

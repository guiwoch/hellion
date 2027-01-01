-- One paragraph's marks: `code` **bold** *it* _it_ [text](url) \*
-- Returns the text without them and its spans, { from, to, highlight, … }, covering all of it.
-- open: the text is still arriving. A mark begun then counts as closed and half a mark isn't
-- shown, so nothing already on screen moves when the rest comes.
local find, sub = string.find, string.sub
local M = {}

local function run(s, base, style, open, put)
  local i, n = 1, #s
  while i <= n do
    local a = find(s, "[\\`*_%[]", i)
    if not a then return put(sub(s, i), base) end
    if a > i then put(sub(s, i, a - 1), base) end
    local c = sub(s, a, a)
    i = a + 1
    if c == "\\" and find(s, "^%p", i) then put(sub(s, i, i), base) i = i + 1
    elseif c == "`" then
      local e = find(s, "`", i, true)
      if e or open then put(sub(s, i, (e or n + 1) - 1), style.code) i = (e or n) + 1
      else put(c, base) end
    elseif c == "*" and sub(s, i, i + 1) == "**" then
      local e = find(s, "***", i + 2, true)
      if e and e > i + 2 then run(sub(s, i + 2, e - 1), style.bold_italic, style, false, put) i = e + 3
      elseif not e and open then return run((sub(s, i + 2):gsub("%*+$", "")), style.bold_italic, style, true, put)
      else put("***", base) i = i + 2 end
    elseif c == "*" and sub(s, i, i) == "*" then
      local e = find(s, "**", i + 1, true)
      if e and e > i + 1 then run(sub(s, i + 1, e - 1), style.bold, style, false, put) i = e + 2
      elseif not e and open then return run((sub(s, i + 1):gsub("%*$", "")), style.bold, style, true, put)
      else put("**", base) i = i + 1 end
    elseif c == "[" then
      local e, label
      local _, m, lbl = find(s, "^%[([^%]]+)%]%(", a)
      if m then
        local depth, j = 1, m + 1
        while j <= n and depth > 0 do
          local ch = sub(s, j, j)
          if ch == "(" then depth = depth + 1
          elseif ch == ")" then depth = depth - 1
          elseif ch:find("%s") then depth = -1 break end
          j = j + 1
        end
        if depth == 0 and j > m + 2 then e, label = j - 1, lbl end
      end
      if not e and open then
        _, e, label = find(s, "^%[([^%]]*)$", a)
        if not e then _, e, label = find(s, "^%[([^%]]+)%]$", a) end
        if not e then _, e, label = find(s, "^%[([^%]]+)%]%([^%s]*$", a) end
      end
      if e then put(label, style.link) i = e + 1 else put(c, base) end
    elseif (c == "*" or c == "_") and (a == 1 or find(s, "^[%s%(]", a - 1)) and (find(s, "^%S", i) or open and i > n) then
      local e = find(s, c, i + 1, true)
      if e and find(s, "^%S", e - 1) and (e == n or find(s, "^[%s%p]", e + 1)) then
        run(sub(s, i, e - 1), base == style.bold and style.bold_italic or style.italic, style, false, put) i = e + 1
      elseif not e and open then run(sub(s, i), base == style.bold and style.bold_italic or style.italic, style, true, put) return
      else put(c, base) end
    else put(c, base) end
  end
end

function M.read(s, base, style, open)
  if not find(s, "[\\`*_%[]") then return s, { 0, #s, base } end
  local out, spans, at = {}, {}, 0
  run(s, base, style, open, function(t, hl)
    if t == "" then return end
    local n = #spans
    if n > 0 and spans[n] == hl and hl == base then spans[n - 1] = at + #t
    else spans[n + 1], spans[n + 2], spans[n + 3] = at, at + #t, hl end
    out[#out + 1] = t
    at = at + #t
  end)
  return table.concat(out), spans
end
return M

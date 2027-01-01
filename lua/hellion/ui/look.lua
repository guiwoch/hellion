-- How a conversation looks: the markdown style, and the kinds of content only Hellion has.
local blocks = require("engine").blocks
local M = {}

-- Text begins 2 cells in and ends 3 before the window's edge; what has a band ends 1 before;
-- what a call shows, and a thought, end 5 before.
M.IN, M.TEXT, M.BAND, M.DEEP = 2, 3, 1, 5
M.STEP = { "┊", "HellionDim" } -- beside what is in a work block
M.BODY = { "│", "HellionGuide", 2 } -- beside a call's details
M.THOUGHT = { "│", "HellionGuide" }

blocks.styles.hellion = {
  text = "HellionText", bold = "HellionBold", italic = "HellionItalic", bold_italic = "HellionBoldItalic", code = "HellionCode",
  link = "HellionLink", title = "HellionHeading", bullet = "HellionBullet", quote = "HellionQuote", rule = "HellionRule",
  line = "HellionTableSep", block = "HellionCodeBand", lang = "HellionCodeLang",
}
local USER = { text = "HellionUser", bold = "HellionBold", italic = "HellionItalic", bold_italic = "HellionBoldItalic", code = "HellionCode", link = "HellionLink" }

local function cut(s, room)
  s = vim.trim((s:gsub("%s+", " ")))
  return blocks.fit(s, room)
end

-- rows with a bar at their left and a band to the edge
local function banded(data, width, at, bar)
  local L = { rows = {}, spans = {}, over = {} }
  local edge = width - M.BAND
  function L.add(s, spans, right)
    local n = #L.rows + 1
    if s == "" then s = " " end
    L.rows[n] = s
    L.spans[n] = vim.list_extend({ 0, #s, "HellionUserBand" }, spans or {})
    local rw = right and blocks.width(right) or 0
    local from = at + blocks.width(s)
    L.over[n] = { at - 2, bar, data.bar }
    if edge - rw > from then vim.list_extend(L.over[n], { from, (" "):rep(edge - rw - from), "HellionUserBand" }) end
    if right then vim.list_extend(L.over[n], { edge - rw, right, "HellionUserTime" }) end
  end
  return L
end

-- What you sent, its bar in the two cells before the text. data: text, right (its time), bar, base (highlights), quotes { [i] = open }
blocks.add("hellion.message", function(data, text, width, indent)
  local L = banded(data, width, indent, "▍ ")
  local room = math.max(1, width - indent - M.TEXT)
  local function wrapped(s, base, lead, lead_hl)
    local t, spans = blocks.inline(s, base, USER, false)
    if lead then t, spans = s, { 0, #s, base } end
    local p = blocks.wrap(t, room - blocks.width(lead or ""))
    for i = 1, #p, 2 do
      local a, b, off = p[i] - 1, p[i + 1], #(lead or "")
      local out = lead and { 0, #lead_hl[1], lead_hl[2] } or {}
      for k = 1, #spans, 3 do
        local x, y = math.max(spans[k], a), math.min(spans[k + 1], b)
        if y > x then vim.list_extend(out, { x - a + off, y - a + off, spans[k + 2] }) end
      end
      local row = ((lead or "") .. t:sub(a + 1, b)):gsub("%s+$", "")
      for from, to in row:gmatch("()%[Image\194\160#%d+%]()") do vim.list_extend(out, { from - 1, to - 1, "HellionImage" }) end
      L.add(row, out)
    end
  end
  local BAR = { "│ ", "HellionQueuedBar" }
  L.add("", nil, data.right)
  local whole = vim.trim(text):match('^<pasted_content id="[^"]*">\n(.*)\n</pasted_content id="[^"]*">$')
  if whole and not whole:find("<pasted_content id=", 1, true) then text = whole end
  local lines, i, pasted, quotes = vim.split(text, "\n", { plain = true }), 1, false, 0
  while i <= #lines do
    local s = lines[i]
    i = i + 1
    if s:find('^%s*<pasted_content id="[^"]*">%s*$') then
      pasted = true
      L.add("pasted", { 0, 6, "HellionUserTime" })
    elseif pasted and s:find('^%s*</pasted_content id="[^"]*">%s*$') then pasted = false
    elseif pasted then
      local ind = s:match("^%s*")
      wrapped(s:sub(#ind + 1), "HellionPasted", "│ " .. ind, BAR)
    elseif s:find("^>") then
      local q = { (s:gsub("^> ?", "")) }
      while lines[i] and lines[i]:find("^>") do q[#q + 1] = lines[i]:gsub("^> ?", "") i = i + 1 end
      if lines[i] == "" then i = i + 1 end
      while q[1] and not q[1]:find("%S") do table.remove(q, 1) end
      while q[1] and not q[#q]:find("%S") do table.remove(q) end
      if q[1] then
        quotes = quotes + 1
        local open = data.quotes and data.quotes[quotes]
        local count = #q > 1 and (" · %d lines"):format(#q) or ""
        local icon = open and "↴ " or "↪ "
        local head = open and "quote" or cut(q[1], math.max(8, room - 2 - blocks.width(count)))
        L.add(icon .. head .. count, { 0, #icon, "HellionUserQuoteTag", #icon, #icon + #head, open and "HellionUserTime" or "HellionUserQuote",
          #icon + #head, #icon + #head + #count, "HellionUserTime" })
        for _, l in ipairs(open and q or {}) do
          if l == "" then L.add("│", { 0, #"│", "HellionQueuedBar" })
          else local ind = l:match("^%s*") wrapped(l:sub(#ind + 1), "HellionUserQuote", "│ " .. ind, BAR) end
        end
      end
    else wrapped((vim.trim(s):gsub("%[Image #(%d+)%]", "[Image\194\160#%1]")), data.base) end
  end
  L.add("")
  return L.rows, L.spans, L.over
end)

local function within(spans, a, b, off, out)
  for k = 1, #spans, 3 do
    local x, y = math.max(spans[k], a), math.min(spans[k + 1], b)
    if y > x then vim.list_extend(out, { x - a + off, y - a + off, spans[k + 2] }) end
  end
  return out
end

-- A call's input or output. data: text, lang, hl (one colour for all), most (rows, then "… n more lines")
blocks.add("hellion.code", function(data, text, width, indent)
  local lines = vim.split(text, "\n", { plain = true })
  local more = #lines - (data.most or math.huge)
  if more > 0 then lines = vim.list_slice(lines, 1, data.most) end
  local hls = data.hl and {} or data.lang == "bash" and M.shell(lines) or blocks.colours(lines, data.lang)
  local avail, rows, spans = math.max(10, width - M.DEEP - indent), {}, {}
  local lead = {}
  for i, s in ipairs(lines) do
    local p = blocks.wrap_code(s, avail)
    for k = 1, #p, 2 do
      rows[#rows + 1] = s:sub(p[k] + 1, p[k + 1])
      lead[#rows] = k > 1 and 2 or 0
      spans[#rows] = within(data.hl and { 0, #s, data.hl } or hls[i] or {}, p[k], p[k + 1], 0, {})
    end
  end
  if more > 0 then
    local s = ("… %d more lines (gy copies all)"):format(more)
    rows[#rows + 1] = s
    spans[#rows] = { 0, #s, "HellionDim" }
  end
  return rows, spans, nil, lead
end)

-- A shell command's colours, what it writes in a here-document in that one's own language.
local function heredoc(cmd)
  local f = cmd:match("cat%s*>>?%s*['\"]?([^%s'\"]+)") or cmd:match("tee%s+%-?a?%s*['\"]?([^%s'\"]+)")
  if f then return vim.filetype.match({ filename = f }) end
  if cmd:find("python[%d.]*%s") or cmd:find("python[%d.]*$") then return "python" end
  if cmd:find("nvim%s.*%-l") or cmd:find("%f[%w]lua%s") then return "lua" end
  if cmd:find("%f[%w]node%s") then return "javascript" end
  if cmd:find("%f[%w]ba?sh%s") or cmd:find("%f[%w]sh%s*%-") then return "bash" end
  if cmd:find("psql") or cmd:find("sqlite3") then return "sql" end
end
function M.shell(lines)
  local shell, bodies, i = {}, {}, 1
  while i <= #lines do
    shell[i] = lines[i]
    local tag = lines[i]:match("<<%-?%s*['\"]?([%w_]+)['\"]?")
    i = i + 1
    if tag then
      local from = i
      while i <= #lines and vim.trim(lines[i]) ~= tag do shell[i] = "" i = i + 1 end
      bodies[#bodies + 1] = { from, i - 1, heredoc(lines[from - 1]) }
    end
  end
  local hls = blocks.colours(shell, "bash")
  for _, b in ipairs(bodies) do
    if b[3] and b[2] >= b[1] then
      local sub = blocks.colours(vim.list_slice(lines, b[1], b[2]), b[3])
      for k = b[1], b[2] do hls[k] = sub[k - b[1] + 1] end
    end
  end
  return hls
end

-- What a call changed. data: files { { file, hunks = { { old, new, lines } } } }, names (say each file's)
blocks.add("hellion.diff", function(data, _, width, indent)
  local rows, spans, over, lead_of = {}, {}, {}, {}
  local avail, edge = math.max(10, width - M.DEEP - indent), width - M.BAND
  local function add(s, sp) rows[#rows + 1] = s spans[#rows] = { 0, #s, sp } end
  for _, f in ipairs(data.files) do
    if data.names then add(vim.fn.fnamemodify(f.file, ":~:."), "HellionToolHint") end
    local ft = vim.filetype.match({ filename = f.file }) or ""
    for hi, h in ipairs(f.hunks) do
      local code = {}
      for i, l in ipairs(h.lines) do code[i] = l:sub(2) end
      local hls, old, new = blocks.colours(code, ft), h.old, h.new
      local digits = #tostring(math.max(old, new) + #h.lines)
      if hi > 1 then add((" "):rep(digits - 1) .. "⋯", "HellionDim") end
      for i, l in ipairs(h.lines) do
        local sign, n = l:sub(1, 1), new
        if sign == "-" then n, old = old, old + 1
        elseif sign == "+" then new = new + 1
        else old, new = old + 1, new + 1 end
        local band = sign == "+" and "HellionDiffAdd" or sign == "-" and "HellionDiffDel" or nil
        local lead = ("%" .. digits .. "d %s "):format(n, band and sign or " ")
        local s = lead .. code[i]
        local all = { 0, digits, "HellionDim" }
        if band then vim.list_extend(all, { digits + 1, digits + 2, band .. "Sign" }) end
        for k = 1, #(hls[i] or {}), 3 do vim.list_extend(all, { hls[i][k] + #lead, hls[i][k + 1] + #lead, hls[i][k + 2] }) end
        local p = blocks.wrap_code(s, avail)
        for k = 1, #p, 2 do
          local first = k > 1 and (" "):rep(#lead - 2) or ""
          rows[#rows + 1] = first .. s:sub(p[k] + 1, p[k + 1])
          local row = rows[#rows]
          lead_of[#rows] = k > 1 and 2 or 0
          spans[#rows] = within(all, p[k], p[k + 1], #first, band and { 0, #row, band } or {})
          local w = indent + lead_of[#rows] + blocks.width(row)
          if band and edge > w then over[#rows] = { w, (" "):rep(edge - w), band } end
        end
      end
    end
  end
  return rows, spans, over, lead_of
end)

-- The top: the logo and what you are talking to. data: label, model, cwd
blocks.add("hellion.header", function(data, _, width)
  local rows, spans = {}, {}
  local facts = { acp_label = data.label, model_label = data.model, cwd = data.cwd }
  for i, r in ipairs(require("hellion.header").rows(facts, math.max(10, width - M.TEXT), {})) do
    rows[i], spans[i] = r.text, {}
    for _, h in ipairs(r.hls) do vim.list_extend(spans[i], { h[1], h[2], h[3] }) end
  end
  return rows, spans
end)

return M

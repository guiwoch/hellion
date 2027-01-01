-- How a conversation looks: the markdown style, and the kinds of content only Hellion has.
local blocks = require("engine").blocks
local M = {}

function M.highlights()
  vim.api.nvim_set_hl(0, "EngineLit", { link = "HellionTreeFocus" })
  vim.api.nvim_set_hl(0, "EngineCursor", { link = "HellionTreeCursor" })
end

-- Text begins 2 cells in and ends 3 before the window's edge; what has a band ends 1 before;
-- what a call shows, and a thought, end 5 before.
M.IN, M.TEXT, M.BAND, M.DEEP = 2, 3, 1, 5
M.FURTHER = 2 -- a line of code that goes on, this much further in
M.STEP = { "┊", "HellionDim" } -- beside what is in a work block
M.BODY = { "│", "HellionGuide", 2 } -- beside a call's details
M.THOUGHT = { "│", "HellionGuide" }

blocks.styles.hellion = {
  text = "HellionText", bold = "HellionBold", italic = "HellionItalic", bold_italic = "HellionBoldItalic", code = "HellionCode",
  link = "HellionLink", title = "HellionHeading", bullet = "HellionBullet", quote = "HellionQuote", rule = "HellionRule",
  line = "HellionTableSep", block = "HellionCodeBand", lang = "HellionCodeLang",
  signs = { bullet = "•", quote = "▏ ", rule = "─", column = " │ ", cross = "─┼─" }, further = M.FURTHER,
}
local USER = { text = "HellionUser", bold = "HellionBold", italic = "HellionItalic", bold_italic = "HellionBoldItalic", code = "HellionCode", link = "HellionLink" }

local function cut(s, room)
  s = vim.trim((s:gsub("%s+", " ")))
  return blocks.fit(s, room)
end

-- rows with a bar at their left and a band to the edge
local function banded(data, width, at, bar)
  local L = { rows = {}, spans = {}, over = {}, join = {}, marks = {} }
  local edge = width - M.BAND
  function L.add(s, spans, right, join, band)
    local n = #L.rows + 1
    if s == "" then s = " " end
    L.rows[n], L.join[n] = s, join
    band = band or "HellionUserBand"
    L.spans[n] = vim.list_extend({ 0, #s, band }, spans or {})
    L.over[n] = blocks.edge(at + blocks.width(s), edge, band, right and { { right, "HellionUserTime" } }, { at - 2, bar, data.bar })
  end
  return L
end

-- What you sent, its bar in the two cells before the text. data: text, right (its time), bar, base (highlights), quotes { [i] = open },
-- choices { items = { label, … }, sel, notes = { { text, warn }, … } } (see panel.lua)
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
      blocks.cut(spans, a, b, off, out)
      local row = ((lead or "") .. t:sub(a + 1, b)):gsub("%s+$", "")
      local imgs
      for from, num, to in row:gmatch("()%[Image\194\160#(%d+)%]()") do
        vim.list_extend(out, { from - 1, to - 1, "HellionImage" })
        imgs = imgs or {}
        imgs[#imgs + 1] = { from - 1, to - 1, tonumber(num) }
      end
      L.add(row, out, nil, i > 1 and blocks.join(t:sub(p[i - 1] + 1, p[i] - 1), off) or nil)
      if imgs then L.marks[#L.rows] = { imgs = imgs } end
    end
  end
  local BAR = { "│ ", "HellionQueuedBar" }
  L.add("", nil, data.right, blocks.NOT)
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
        local from = #L.rows + 1
        local icon = open and "↴ " or "↪ "
        local head = open and "quote" or cut(q[1], math.max(8, room - 2 - blocks.width(count)))
        L.add(icon .. head .. count, { 0, #icon, "HellionUserQuoteTag", #icon, #icon + #head, open and "HellionUserTime" or "HellionUserQuote",
          #icon + #head, #icon + #head + #count, "HellionUserTime" })
        for _, l in ipairs(open and q or {}) do
          if l == "" then L.add("│", { 0, #"│", "HellionQueuedBar" })
          else local ind = l:match("^%s*") wrapped(l:sub(#ind + 1), "HellionUserQuote", "│ " .. ind, BAR) end
        end
        for k = from, #L.rows do L.marks[k] = { quote = quotes } end
      end
    else wrapped((vim.trim(s):gsub("%[Image #(%d+)%]", "[Image\194\160#%1]")), data.base) end
  end
  local c = data.choices or { items = {} }
  if c.items[1] then L.add("") end
  for i, label in ipairs(c.items) do
    local on, number = i == c.sel, i .. ". "
    local s = (on and "❯ " or "  ") .. number .. label
    L.add(s, on and { 0, #s, "HellionPick" } or { 2, 2 + #number, "HellionDim", 2 + #number, #s, "HellionUser" }, nil, nil, on and "HellionPick" or nil)
    L.marks[#L.rows] = { item = i }
  end
  if c.notes and c.notes[1] then L.add("") end
  for _, n in ipairs(c.notes or {}) do
    local t = "  " .. n[1]
    local p = blocks.wrap(t, math.max(10, room - 6))
    if blocks.width(t) <= room then p = { 1, #t } end
    for i = 1, #p, 2 do
      local row = (i > 1 and "      " or "") .. t:sub(p[i], p[i + 1])
      L.add(row, { 0, #row, n.warn and "HellionWarn" or "HellionDim" })
    end
  end
  L.add("", nil, nil, blocks.NOT)
  return L.rows, L.spans, L.over, nil, L.join, L.marks
end)

-- A list to pick from, or the plan's use; see panel.lua. data: bar, title, foot, items, sel, usage, extra (parts of a last row)
blocks.add("hellion.panel", function(data, _, width, indent)
  local L = banded(data, width, indent, "▍ ")
  local room = math.max(10, width - M.BAND - indent - 2)
  local function put(parts, mark, band)
    local s, spans = "", {}
    for _, p in ipairs(parts) do vim.list_extend(spans, { #s, #s + #p[1], p[2] }) s = s .. p[1] end
    local cut = blocks.fit(s, room)
    if cut ~= s then spans = blocks.cut(spans, 0, #cut, 0, {}) end
    L.add(cut, spans, nil, nil, band)
    L.marks[#L.rows] = mark
  end
  L.add("", nil, data.foot .. " ")
  put({ { data.title, "HellionHeading" } })
  L.add("")
  for i, it in ipairs(data.items) do
    local about = (it.desc or "") ~= "" and "  " .. it.desc or ""
    if data.usage then
      if i > 1 then L.add("") end
      put({ { "  " .. it.label, "HellionText" } })
      local n = it.used and math.max(0, math.min(16, math.floor(it.used / 100 * 16 + 0.5)))
      put(n and { { "  ", "HellionDim" }, { ("█"):rep(n), it.used >= 80 and "HellionToolError" or it.used >= 50 and "HellionHeading" or "HellionToolDone" }, { ("░"):rep(16 - n), "HellionRule" }, { about, "HellionDim" } }
        or { { about, "HellionDim" } })
    else
      local on, now = i == data.sel, it.current
      local sign, number = on and "❯ " or now and "● " or "  ", i <= 9 and i .. ". " or "   "
      if on then put({ { sign .. number .. it.label .. about, "HellionPick" } }, { item = i }, "HellionPick")
      else put({ { sign, now and "HellionToolDone" or "HellionDim" }, { number, "HellionDim" }, { it.label, now and "HellionBold" or "HellionText" }, { about, "HellionDim" } }, { item = i }) end
    end
  end
  if data.extra then L.add("") put(data.extra) end
  L.add("")
  return L.rows, L.spans, L.over, nil, L.join, L.marks
end)

-- A call's input or output. data: text, lang, hl (one colour for all), most (rows, then "… n more lines")
blocks.add("hellion.code", function(data, text, width, indent)
  local lines = vim.split(text, "\n", { plain = true })
  local more = #lines - (data.most or math.huge)
  if more > 0 then lines = vim.list_slice(lines, 1, data.most) end
  local hls = data.hl and {} or data.lang == "bash" and M.shell(lines) or blocks.colours(lines, data.lang)
  local avail, rows, spans = math.max(10, width - M.DEEP - indent), {}, {}
  local lead, join = {}, {}
  for i, s in ipairs(lines) do
    local p = blocks.wrap_code(s, avail, M.FURTHER)
    for k = 1, #p, 2 do
      rows[#rows + 1] = s:sub(p[k] + 1, p[k + 1])
      lead[#rows] = k > 1 and M.FURTHER or 0
      join[#rows] = k > 1 and blocks.join("") or nil
      spans[#rows] = blocks.cut(data.hl and { 0, #s, data.hl } or hls[i] or {}, p[k], p[k + 1], 0, {})
    end
  end
  if more > 0 then
    local s = ("… %d more lines (gy copies all)"):format(more)
    rows[#rows + 1] = s
    spans[#rows] = { 0, #s, "HellionDim" }
  end
  return rows, spans, nil, lead, join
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
  local rows, spans, over, lead_of, join = {}, {}, {}, {}, {}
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
        local p = blocks.wrap_code(s, avail, M.FURTHER)
        for k = 1, #p, 2 do
          local first = k > 1 and (" "):rep(#lead - M.FURTHER) or ""
          rows[#rows + 1] = first .. s:sub(p[k] + 1, p[k + 1])
          local row = rows[#rows]
          lead_of[#rows] = k > 1 and M.FURTHER or 0
          join[#rows] = k > 1 and blocks.join("", #first) or nil
          spans[#rows] = blocks.cut(all, p[k], p[k + 1], #first, band and { 0, #row, band } or {})
          over[#rows] = band and blocks.edge(indent + lead_of[#rows] + blocks.width(row), edge, band)
        end
      end
    end
  end
  return rows, spans, over, lead_of, join
end)

return M

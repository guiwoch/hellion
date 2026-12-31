-- Stateless look, markdown/code/table/diagram row builders, and formatting helpers.
local api = vim.api
local M = {}

M.MAX_WIDTH = 0 -- 0: no cap, text fills the window
M.MAX_OUTPUT = 60
M.D2 = { "d2", "--theme=200", "--pad=24", "--layout=elk", "-" }
M.DIAGRAMS = { d2 = true, mermaid = true }
M.TEXT_RENDERERS = { mermaid = { "mermaid-ascii", "-p", "0", "-x", "4", "-y", "1" } }

local width = vim.fn.strdisplaywidth
M.width = width

-- Gruber Darker palette (the config's `palette` overrides it, see config.lua)
local BASE = {
  bg1 = "#1f1f1f", bg2 = "#282828", bg3 = "#453d41", fg = "#e4e4ef", fg2 = "#f5f5f5",
  dim = "#6a6a6a", yellow = "#ffdd33", brown = "#cc8c3c", quartz = "#95a99f",
  niagara = "#96a6c8", teal = "#00cccc", wisteria = "#9e95c7", green = "#73c936", red = "#f43841",
  shine = "#fff4ba", gold = "#ffd500", shade = "#9f8316", -- (the logo, top to bottom)
}

local C = BASE

local function hl(name, spec) api.nvim_set_hl(0, name, spec) end

-- Sets every highlight group from the palette, then the config's own groups.
-- Runs again when the config changes, so it reads the config each time.
function M.highlights()
  local cfg = require("hellion.config").values
  C = vim.tbl_extend("force", BASE, cfg.palette)
  M.MAX_WIDTH, M.MAX_OUTPUT = cfg.max_width, cfg.max_output
  hl("HellionText", { fg = C.fg })
  hl("HellionBold", { fg = C.fg2, bold = true })
  hl("HellionItalic", { fg = C.fg, italic = true })
  hl("HellionBoldItalic", { fg = C.fg2, bold = true, italic = true })
  hl("HellionCode", { fg = C.brown })
  hl("HellionLink", { fg = C.niagara, underline = true })
  hl("HellionHeading", { fg = C.yellow, bold = true })
  hl("HellionBullet", { fg = C.niagara })
  hl("HellionQuote", { fg = C.quartz, italic = true })
  hl("HellionRule", { fg = C.bg3 })
  hl("HellionDiagram", { fg = C.niagara })
  hl("HellionUser", { fg = C.fg2, bg = C.bg2 })
  hl("HellionUserBar", { fg = C.yellow, bg = C.bg2 })
  hl("HellionUserBand", { bg = C.bg2 })
  hl("HellionUserTime", { fg = C.dim, bg = C.bg2 })
  hl("HellionCodeBand", { bg = C.bg1 })
  hl("HellionCodeLang", { fg = C.dim, bg = C.bg1 })
  hl("HellionTableSep", { fg = C.bg3 })
  hl("HellionToolDone", { fg = C.green })
  hl("HellionToolError", { fg = C.red })
  hl("HellionToolRunning", { fg = C.dim })
  hl("HellionDiffAdd", { bg = "#1d2b1d" })
  hl("HellionDiffDel", { bg = "#2f1c1c" })
  hl("HellionDiffAddSign", { fg = C.green, bg = "#1d2b1d" })
  hl("HellionDiffDelSign", { fg = C.red, bg = "#2f1c1c" })
  hl("HellionDiffAddCount", { fg = C.green })
  hl("HellionDiffDelCount", { fg = C.red })
  hl("HellionToolName", { fg = C.wisteria, bold = true })
  hl("HellionShell", { fg = C.teal })
  hl("HellionToolHint", { fg = C.quartz })
  hl("HellionGuide", { fg = C.bg3 })
  hl("HellionTreeFocus", { fg = C.yellow, bold = true })
  hl("HellionTreeCursor", { fg = C.yellow, reverse = true, bold = true })
  hl("HellionOutput", { fg = "#9a9a9a" })
  hl("HellionOutputError", { fg = C.red })
  hl("HellionDim", { fg = C.dim })
  hl("HellionWarn", { fg = C.brown }) -- a rewind that would also lose your edits
  hl("HellionNote", { fg = "#a8a8b4" })
  hl("HellionThought", { fg = "#8d88a0", italic = true })
  hl("HellionThoughtHead", { fg = "#7e7994" })
  hl("HellionWork", { fg = C.quartz })
  hl("HellionWorkBand", { bg = "#242424" }) -- (the tool calls row: between the page and your messages)
  hl("HellionPrompt", { fg = C.yellow })
  hl("HellionPick", { fg = C.fg2, bg = C.bg3, bold = true })
  hl("HellionNoCursor", { blend = 100, nocombine = true })
  hl("HellionCommand", { fg = C.niagara, bold = true })
  hl("HellionImage", { fg = C.niagara, bg = C.bg3 })
  hl("HellionLive", { fg = "#a8a8b4" })
  hl("HellionQueuedBar", { fg = C.dim, bg = C.bg2 })
  hl("HellionQueued", { fg = "#a8a8b4", bg = C.bg2 })
  hl("HellionPasted", { fg = "#a8a8b4", bg = C.bg2 })
  hl("HellionReplyMark", { fg = "#8c8c96" })
  hl("HellionReplyMarkActive", { fg = C.fg2 })
  hl("HellionReplyTag", { fg = C.wisteria, bold = true })
  hl("HellionReplyTagActive", { fg = C.yellow, bold = true })
  hl("HellionUserQuote", { fg = C.quartz, bg = C.bg2, italic = true })
  hl("HellionUserQuoteTag", { fg = C.wisteria, bg = C.bg2, bold = true })
  require("hellion.logo").highlights(C)
  require("hellion.anim").setup_highlights()
  require("hellion.anim.swap").forget_colors()
  for name, spec in pairs(cfg.highlights) do pcall(hl, name, spec) end
end

function M.clock(secs)
  secs = math.max(0, math.floor(secs))
  if secs < 60 then return secs .. "s" end
  if secs < 3600 then return ("%dm %02ds"):format(secs / 60, secs % 60) end
  return ("%dh %02dm"):format(secs / 3600, secs % 3600 / 60)
end

-- Inline markdown -> segments {text, group}: markers dropped, styles kept.
function M.inline(s, base)
  base = base or "HellionText"
  local segs, acc, i, n = {}, {}, 1, #s
  local function flush()
    if #acc > 0 then segs[#segs + 1] = { table.concat(acc), base }; acc = {} end
  end
  while i <= n do
    local c = s:sub(i, i)
    if c == "\\" and i < n and s:sub(i + 1, i + 1):match("%p") then
      acc[#acc + 1] = s:sub(i + 1, i + 1); i = i + 2
    elseif c == "`" then
      local j = s:find("`", i + 1, true)
      if j then
        flush(); segs[#segs + 1] = { s:sub(i + 1, j - 1), "HellionCode" }; i = j + 1
      else acc[#acc + 1] = c; i = i + 1 end
    elseif s:sub(i, i + 1) == "**" then
      local j = s:find("**", i + 2, true)
      if j and j > i + 2 then
        flush()
        for _, seg in ipairs(M.inline(s:sub(i + 2, j - 1), "HellionBold")) do segs[#segs + 1] = seg end
        i = j + 2
      else acc[#acc + 1] = "**"; i = i + 2 end
    elseif c == "[" then
      local label, url, e = s:match("^%[([^%]]+)%]%(([^%)%s]+)%)()", i)
      if label then
        flush(); segs[#segs + 1] = { label, "HellionLink", url = url }; i = e
      else acc[#acc + 1] = c; i = i + 1 end
    elseif (c == "*" or c == "_") and s:sub(i + 1, i + 1):match("%S")
        and (i == 1 or s:sub(i - 1, i - 1):match("[%s%(]")) then
      local j = s:find(c, i + 1, true)
      if j and s:sub(j - 1, j - 1):match("%S") and (j == n or s:sub(j + 1, j + 1):match("[%s%p]")) then
        flush()
        segs[#segs + 1] = { s:sub(i + 1, j - 1), base == "HellionBold" and "HellionBoldItalic" or "HellionItalic" }
        i = j + 1
      else acc[#acc + 1] = c; i = i + 1 end
    else
      acc[#acc + 1] = c; i = i + 1
    end
  end
  flush()
  return segs
end

function M.row(text, hls, extra)
  local r = { text = text or "", hls = hls or {} }
  for k, v in pairs(extra or {}) do r[k] = v end
  return r
end

function M.wrap(segs, w, first, rest, extra)
  -- Group consecutive non-whitespace pieces across segment boundaries into
  -- indivisible atoms so punctuation after inline code/bold/links (e.g. `foo`.)
  -- never wraps onto a new line by itself.
  local atoms = {}
  for _, seg in ipairs(segs) do
    local s, hl = seg[1], seg[2]
    local i, n = 1, #s
    while i <= n do
      local ws_s, ws_e = s:find("^%s+", i)
      if ws_s then
        local sp = s:sub(ws_s, ws_e)
        if #atoms > 0 then atoms[#atoms].trail = atoms[#atoms].trail .. sp end
        i = ws_e + 1
      else
        local tok_s, tok_e = s:find("^%S+", i)
        local tok = s:sub(tok_s, tok_e)
        if #atoms > 0 and atoms[#atoms].trail == "" then
          local a = atoms[#atoms]
          a.parts[#a.parts + 1] = { tok, hl }
          a.w = a.w + width(tok)
        else
          atoms[#atoms + 1] = { parts = { { tok, hl } }, trail = "", w = width(tok) }
        end
        i = tok_e + 1
      end
    end
  end

  local rows, text, hls, used = {}, first or "", {}, width(first or "")
  local fresh, pending_sp = true, ""
  local function push()
    rows[#rows + 1] = M.row((text:gsub("%s+$", "")), hls, extra)
    text, hls, used, fresh, pending_sp = rest or "", {}, width(rest or ""), true, ""
  end
  for _, a in ipairs(atoms) do
    local sp = fresh and "" or pending_sp
    if not fresh and used + width(sp) + a.w > w then
      push()
      sp = ""
    end
    if sp ~= "" then
      text, used = text .. sp, used + width(sp)
    end
    for _, p in ipairs(a.parts) do
      local piece, hl = p[1], p[2]
      while width(piece) > w - used and used == width(rest or "") and width(piece) > 1 do
        local cut = vim.fn.strcharpart(piece, 0, math.max(1, w - used))
        hls[#hls + 1] = { #text, #text + #cut, hl }
        text = text .. cut
        piece = piece:sub(#cut + 1)
        push()
      end
      if piece ~= "" then
        hls[#hls + 1] = { #text, #text + #piece, hl }
        text, used, fresh = text .. piece, used + width(piece), false
      end
    end
    pending_sp = a.trail
  end
  if not fresh or #rows == 0 then push() end
  return rows
end

function M.code_highlights(lines, lang)
  local out = {}
  if not lang or lang == "" then return out end
  lang = vim.treesitter.language.get_lang(lang) or lang
  if not pcall(vim.treesitter.language.add, lang) then return out end
  local okq, query = pcall(vim.treesitter.query.get, lang, "highlights")
  if not okq or not query then return out end
  local text = table.concat(lines, "\n")
  local okp, parser = pcall(vim.treesitter.get_string_parser, text, lang)
  if not okp then return out end
  local okt, trees = pcall(function() return parser:parse() end)
  if not okt or not trees[1] then return out end
  for id, node in query:iter_captures(trees[1]:root(), text, 0, -1) do
    local name = query.captures[id]
    if not name:match("^_") and name ~= "spell" and name ~= "nospell" then
      local sr, sc, er, ec = node:range()
      for r = sr, er do
        local line = lines[r + 1] or ""
        local s, e = r == sr and sc or 0, r == er and ec or #line
        if e > s then
          out[r + 1] = out[r + 1] or {}
          table.insert(out[r + 1], { s, e, "@" .. name .. "." .. lang })
        end
      end
    end
  end
  return out
end

function M.heredoc_lang(cmd)
  local f = cmd:match("cat%s*>>?%s*['\"]?([^%s'\"]+)") or cmd:match("tee%s+%-?a?%s*['\"]?([^%s'\"]+)")
  if f then return vim.filetype.match({ filename = f }) end
  if cmd:match("python[%d.]*%s") or cmd:match("python[%d.]*$") then return "python" end
  if cmd:match("nvim%s.*%-l") or cmd:match("%f[%w]lua%s") then return "lua" end
  if cmd:match("%f[%w]node%s") then return "javascript" end
  if cmd:match("%f[%w]ba?sh%s") or cmd:match("%f[%w]sh%s*%-") then return "bash" end
  if cmd:match("psql") or cmd:match("sqlite3") then return "sql" end
end

function M.shell_highlights(lines)
  local shell, bodies, i = {}, {}, 1
  while i <= #lines do
    local line = lines[i]
    shell[i] = line
    local tag = line:match("<<%-?%s*['\"]?([%w_]+)['\"]?")
    i = i + 1
    if tag then
      local from = i
      while i <= #lines and vim.trim(lines[i]) ~= tag do shell[i] = ""; i = i + 1 end
      bodies[#bodies + 1] = { from = from, to = i - 1, lang = M.heredoc_lang(line) }
    end
  end
  local hls = M.code_highlights(shell, "bash")
  for _, b in ipairs(bodies) do
    if b.lang and b.to >= b.from then
      local sub = M.code_highlights(vim.list_slice(lines, b.from, b.to), b.lang)
      for k = b.from, b.to do hls[k] = sub[k - b.from + 1] end
    end
  end
  return hls
end

function M.wrap_code(line, hls, avail)
  if #line <= avail or width(line) <= avail then return { { line, hls } } end
  local out, start = {}, 0
  while start < #line do
    local cells, pos, last_space = 0, start, nil
    while pos < #line do
      local len = vim.str_utf_end(line, pos + 1) + 1
      local cw = width(line:sub(pos + 1, pos + len))
      if cells + cw > (#out == 0 and avail or avail - 2) then break end
      cells = cells + cw
      if line:sub(pos + 1, pos + 1) == " " then last_space = pos + 1 end
      pos = pos + len
    end
    local cut = pos
    if pos < #line and last_space and last_space - start > avail * 0.6 then cut = last_space end
    if cut == start then cut = start + 1 end
    local chunk_hls = {}
    for _, h in ipairs(hls or {}) do
      local a, b = math.max(h[1], start), math.min(h[2], cut)
      if b > a then chunk_hls[#chunk_hls + 1] = { a - start, b - start, h[3] } end
    end
    out[#out + 1] = { line:sub(start + 1, cut), chunk_hls }
    start = cut
  end
  return out
end

local text_cache = {}
function M.diagram_text(d)
  local hit = text_cache[d.hash]
  if hit ~= nil then return hit or nil end
  local ok, res = pcall(function()
    return vim.system(M.TEXT_RENDERERS[d.lang], { stdin = d.body }):wait(3000)
  end)
  local out = false
  if ok and res.code == 0 and res.stdout ~= "" then
    local lines, w = {}, 0
    for _, line in ipairs(vim.split(res.stdout:gsub("%s+$", ""), "\n", { plain = true })) do
      line = line:gsub("%s+$", "")
      lines[#lines + 1] = line
      w = math.max(w, width(line))
    end
    out = { lines = lines, width = w }
  end
  text_cache[d.hash] = out
  return out or nil
end

function M.code_rows(body, lang, pre, w, diagram_source)
  diagram_source = diagram_source or {}
  local lines = vim.split(body, "\n", { plain = true })
  local hls = M.code_highlights(lines, lang)
  local diagram = M.DIAGRAMS[lang] and { lang = lang, body = body, hash = vim.fn.sha256(body):sub(1, 16) } or nil
  local text = diagram and M.TEXT_RENDERERS[lang] and not diagram_source[diagram.hash] and M.diagram_text(diagram)
  if text and text.width <= w - 2 then
    local extra = { pre = pre, diagram = diagram }
    local rows = { M.row("", {}, vim.tbl_extend("force", extra,
      { tail = { { lang .. " · za source" .. (lang == "d2" and " · <leader>ap picture " or " "), "HellionCodeLang" } } })) }
    for _, line in ipairs(text.lines) do
      rows[#rows + 1] = M.row(line, { { 0, #line, "HellionDiagram" } }, extra)
    end
    return rows
  end
  if diagram and lang == "d2" and not diagram_source[diagram.hash] then
    return { M.row("", {}, { pre = pre, band = "HellionCodeBand", band_w = w, diagram = diagram, anchor = true,
      tail = { { lang .. " diagram · za source · <leader>ap enlarge ", "HellionCodeLang" } } }) }
  end
  local label = diagram and (lang .. " · za diagram ") or (lang .. " ")
  local extra = { pre = pre, band = "HellionCodeBand", band_w = w, diagram = diagram }
  local rows = { M.row("", {}, vim.tbl_extend("force", extra,
    { tail = lang ~= "" and { { label, "HellionCodeLang" } } or nil })) }
  for i, line in ipairs(lines) do
    rows[#rows + 1] = M.row(line, hls[i] or {}, extra)
  end
  rows[#rows + 1] = M.row("", {}, extra)
  return rows
end

function M.table_rows(lines, pre, w)
  local grid = {}
  for _, line in ipairs(lines) do
    local body = line:gsub("^%s*|", ""):gsub("|%s*$", "")
    if not body:match("^[%s:|%-]+$") then
      local cells = {}
      for cell in (body .. "|"):gmatch("(.-)|") do cells[#cells + 1] = vim.trim(cell) end
      grid[#grid + 1] = cells
    end
  end
  local ncols = 0
  for _, cells in ipairs(grid) do ncols = math.max(ncols, #cells) end
  if ncols == 0 then return {} end

  local segs, nat = {}, {}
  for r, cells in ipairs(grid) do
    segs[r] = {}
    for c = 1, ncols do
      local s = M.inline(cells[c] or "", r == 1 and "HellionBold" or "HellionText")
      segs[r][c] = s
      local vis = 0
      for _, sg in ipairs(s) do vis = vis + width(sg[1]) end
      nat[c] = math.max(nat[c] or 0, vis, 1)
    end
  end

  local room = w - 3 * (ncols - 1)
  local widths, order, left = {}, {}, room
  for c = 1, ncols do order[c] = c end
  table.sort(order, function(a, b) return nat[a] < nat[b] end)
  for i, c in ipairs(order) do
    local share = math.floor(left / (ncols - i + 1))
    widths[c] = math.max(math.min(nat[c], share), math.min(nat[c], 6))
    left = left - widths[c]
  end

  local SEP = " │ "
  local function rule(cross)
    local parts = {}
    for c = 1, ncols do parts[c] = string.rep("─", widths[c]) end
    local t = table.concat(parts, "─" .. cross .. "─")
    return M.row(t, { { 0, #t, "HellionTableSep" } }, { pre = pre })
  end

  local rows, multiline = {}, false
  local wrapped = {}
  for r = 1, #grid do
    wrapped[r] = {}
    for c = 1, ncols do
      wrapped[r][c] = M.wrap(segs[r][c], widths[c], "", "")
      if r > 1 and #wrapped[r][c] > 1 then multiline = true end
    end
  end
  for r = 1, #grid do
    local height = 1
    for c = 1, ncols do height = math.max(height, #wrapped[r][c]) end
    for k = 1, height do
      local text, hls = "", {}
      for c = 1, ncols do
        local cell = wrapped[r][c][k]
        local ctext = cell and cell.text or ""
        for _, h in ipairs(cell and cell.hls or {}) do
          hls[#hls + 1] = { #text + h[1], #text + h[2], h[3] }
        end
        text = text .. ctext
        if c < ncols then
          text = text .. string.rep(" ", widths[c] - width(ctext))
          hls[#hls + 1] = { #text + 1, #text + 1 + #"│", "HellionTableSep" }
          text = text .. SEP
        end
      end
      rows[#rows + 1] = M.row((text:gsub("%s+$", "")), hls, { pre = pre })
    end
    if r == 1 or (multiline and r < #grid) then
      rows[#rows + 1] = rule("┼")
    end
  end
  return rows
end

function M.markdown_rows(text, pre, w, base, diagram_source)
  local rows, lines, i = {}, vim.split(text, "\n", { plain = true }), 1
  local function blank()
    if #rows > 0 and (rows[#rows].text ~= "" or rows[#rows].band) then
      rows[#rows + 1] = M.row("", {}, { pre = pre })
    end
  end
  local function add(list) for _, r in ipairs(list) do rows[#rows + 1] = r end end
  while i <= #lines do
    local line = lines[i]
    local fence, lang = line:match("^%s*(```+)%s*([%w_+-]*)")
    if not fence then fence, lang = line:match("^%s*(~~~+)%s*([%w_+-]*)") end
    if fence then
      local body, j = {}, i + 1
      while j <= #lines and not lines[j]:match("^%s*" .. vim.pesc(fence)) do
        body[#body + 1] = lines[j]; j = j + 1
      end
      blank(); add(M.code_rows(table.concat(body, "\n"), lang or "", pre, w, diagram_source)); blank()
      i = j + 1
    elseif line:match("^%s*$") then
      blank(); i = i + 1
    elseif line:match("^#+%s") then
      blank()
      add(M.wrap(M.inline((line:gsub("^#+%s+", "")), "HellionHeading"), w, "", "", { pre = pre }))
      i = i + 1
    elseif line:match("^%s*[-*_]%s*[-*_]%s*[-*_][-*_%s]*$") then
      blank()
      local t = string.rep("─", w)
      rows[#rows + 1] = M.row(t, { { 0, #t, "HellionRule" } }, { pre = pre })
      i = i + 1
    elseif line:match("^%s*|") then
      local block, j = {}, i
      while j <= #lines and lines[j]:match("^%s*|") do block[#block + 1] = lines[j]; j = j + 1 end
      blank(); add(M.table_rows(block, pre, w)); i = j
    elseif line:match("^%s*>") then
      local body = line:gsub("^%s*>%s?", "")
      local qpre = vim.list_extend(vim.deepcopy(pre), { { "▏ ", "HellionQuote" } })
      add(M.wrap(M.inline(body, "HellionQuote"), w - 2, "", "", { pre = qpre }))
      i = i + 1
    else
      local indent, marker, body = line:match("^(%s*)([-*+])%s+(.*)$")
      local num
      if not marker then indent, num, body = line:match("^(%s*)(%d+[.)])%s+(.*)$") end
      if marker or num then
        local lead = string.rep(" ", math.floor(#indent / 2) * 2)
        local bullet = marker and "• " or (num .. " ")
        local first = lead .. bullet
        local r = M.wrap(M.inline(body, base), w, first, string.rep(" ", width(first)), { pre = pre })
        table.insert(r[1].hls, 1, { #lead, #lead + #bullet - 1, "HellionBullet" })
        add(r)
        i = i + 1
      else
        local para, j = { line }, i + 1
        while j <= #lines and lines[j]:match("%S") and not lines[j]:match("^%s*[-*+>|#]")
            and not lines[j]:match("^%s*%d+[.)]%s") and not lines[j]:match("^%s*```") do
          para[#para + 1] = lines[j]; j = j + 1
        end
        add(M.wrap(M.inline(table.concat(para, " "), base), w, "", "", { pre = pre }))
        i = j
      end
    end
  end
  while #rows > 0 and rows[#rows].text == "" and not rows[#rows].band do rows[#rows] = nil end
  return rows
end

return M

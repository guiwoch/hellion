-- What is in the message box, as plain data: no window here.
local M = {}

-- every [Image #N] with a file: { n, row, from, to }, 0-based, in order. images: { [n] = file }
function M.images(lines, images)
  local out = {}
  for i, l in ipairs(lines) do
    for a, n, b in l:gmatch("()%[Image #(%d+)%]()") do
      n = tonumber(n)
      if images[n] then out[#out + 1] = { n = n, row = i - 1, from = a - 1, to = b - 1 } end
    end
  end
  return out
end

-- a message back in the box: its k-th marker is the message's k-th file
function M.files(text, files)
  local out, k = {}, 0
  for n in text:gmatch("%[Image #(%d+)%]") do
    k = k + 1
    if files and files[k] then out[tonumber(n)] = files[k] end
  end
  return out
end

-- what was typed and what was pasted, in order: { { text, pasted }, … }, without the blank ends.
-- pastes: { { row, col, end row, end col }, … }, 0-based
function M.parts(lines, pastes)
  local at, text, ranges, out, pos = { 0 }, table.concat(lines, "\n"), {}, {}, 0
  for i = 1, #lines do at[i + 1] = at[i] + #lines[i] + 1 end
  for _, p in ipairs(pastes) do
    local s, e = at[p[1] + 1] + p[2], math.min(#text, (at[p[3] + 1] or #text) + p[4])
    if e > s then ranges[#ranges + 1] = { s, e } end
  end
  table.sort(ranges, function(a, b) return a[1] < b[1] or (a[1] == b[1] and a[2] > b[2]) end)
  local merged = {}
  for _, r in ipairs(ranges) do
    local prev = merged[#merged]
    if prev and r[1] <= prev[2] then prev[2] = math.max(prev[2], r[2])
    else merged[#merged + 1] = { r[1], r[2] } end
  end
  for _, r in ipairs(merged) do
    if r[1] > pos then out[#out + 1] = { text:sub(pos + 1, r[1]), false } pos = r[1] end
    if r[2] > pos then out[#out + 1] = { text:sub(pos + 1, r[2]), true } pos = r[2] end
  end
  if pos < #text then out[#out + 1] = { text:sub(pos + 1), false } end
  while out[1] and not out[1][1]:find("%S") do table.remove(out, 1) end
  while out[1] and not out[#out][1]:find("%S") do table.remove(out) end
  if out[1] then
    out[1][1] = out[1][1]:gsub("^%s+", "")
    out[#out][1] = out[#out][1]:gsub("%s+$", "")
  end
  return out
end

-- where `new` differs from `old`: from, to, in bytes of new; nil when nothing came
function M.came(old, new)
  local p, q = 0, 0
  while p < #old and p < #new and old:byte(p + 1) == new:byte(p + 1) do p = p + 1 end
  while q < #old - p and q < #new - p and old:byte(#old - q) == new:byte(#new - q) do q = q + 1 end
  if #new - q > p then return p, #new - q end
end
-- byte -> row, col
function M.place(lines, off)
  for i, l in ipairs(lines) do
    if off <= #l then return i - 1, off end
    off = off - #l - 1
  end
  return #lines - 1, #lines[#lines]
end

-- the commands for what was typed after "/", the best first: the same, begins so, a part begins so, has it, and only when
-- none does, alike (fuzzy(names, typed) -> names). commands: { { name, desc, hint, also = true: another name of one, only found by typing }, … }
function M.matching(commands, typed, fuzzy)
  local low, tiers, rest, by = typed:lower(), { {}, {}, {}, {} }, {}, {}
  for _, c in ipairs(commands) do
    if not by[c.name] and not (c.also and low == "") then
      by[c.name] = c
      local n = c.name:lower()
      local t = n == low and 0 or n:sub(1, #low) == low and 1 or n:find("[:%-]" .. vim.pesc(low)) and 2 or n:find(low, 1, true) and 3
      if t == 0 then table.insert(tiers[1], 1, c) elseif t then table.insert(tiers[t], c) else rest[#rest + 1] = c.name end
    end
  end
  if #low > 1 and #tiers[1] + #tiers[2] + #tiers[3] == 0 then for _, n in ipairs(fuzzy(rest, typed)) do table.insert(tiers[4], by[n]) end end
  local out = {}
  for _, t in ipairs(tiers) do vim.list_extend(out, t) end
  return out
end

-- the menu of them, as nodes for the engine: at most `most` rows, the chosen one in sight; when there are more, which one of how many it is
function M.menu(found, chosen, width, most, wide)
  local high = math.min(most, #found)
  local top = math.max(1, math.min(chosen - math.floor(high / 2), #found - high + 1))
  local names, out = 0, {}
  for i = top, top + high - 1 do names = math.max(names, wide.width(found[i].name) + 1) end
  names = math.min(names, math.floor(width / 2))
  for i = top, top + high - 1 do
    local name = "/" .. found[i].name
    local short = wide.fit(name, names)
    out[#out + 1] = { set = "row" .. i - top + 1, kind = "line", right = i == chosen and #found > high and { { ("%d/%d "):format(i, #found), "PmenuSel" } } or vim.NIL, band = i == chosen and { "PmenuSel", 0 } or vim.NIL, parts = {
      { " ", "HellionDim" }, { short .. (" "):rep(names - wide.width(short) + 2), "HellionCommand" }, { found[i].desc or "", "HellionDim", cut = true } } }
  end
  return out
end

return M

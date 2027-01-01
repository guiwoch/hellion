-- The list of sessions one starts from. Plain data in, nodes for the engine out.
-- s: { sessions = { { provider, id, title, alias, preview, mtime, size, cwd, branch, pinned, parked, state } }, filter, parked, help, loading,
--   here = { folder, … } (one folder, in each way it is written), home, current = id, live = { [id] = { status } }, now, width,
--   prompt = { key = the row it is under, warning, warn_hl, sel, options = { { label } } } }
-- Ids: "new", "session:PROVIDER:ID" and the same with "/about" for its second row, "choice:N".
local blocks = require("engine").blocks
local M = {}

local KEYS = { { "<CR>", "open / resume session" }, { "n", "new session in this folder (pick the agent)" }, { "A", "open on another account" }, { "s", "star / pin to top" }, { "r", "rename session" },
  { "p", "park / unpark session" }, { "H", "show / hide parked sessions" }, { "/", "filter by title, last message, agent, folder, branch" }, { "R", "refresh list" }, { "<Esc>", "clear filter / cancel / back" }, { "?", "hide keys" } }

local function short(path, home)
  if not path or path == "" or path == home then return "~" end
  return home and vim.startswith(path, home .. "/") and "~/" .. path:sub(#home + 2) or path
end
local function age(at, now)
  if not at or at <= 0 then return "" end
  local d = math.max(0, now - at)
  if d < 60 then return "just now" elseif d < 3600 then return math.floor(d / 60) .. "m ago" elseif d < 86400 then return math.floor(d / 3600) .. "h ago"
  elseif d < 172800 then return "yesterday" elseif d < 604800 then return math.floor(d / 86400) .. "d ago" end
  return os.date("%b %d", at)
end
local function size(n)
  if not n or n <= 0 then return "" end
  return n < 1024 * 1024 and math.max(1, math.floor(n / 1024 + 0.5)) .. " KB" or ("%.1f MB"):format(n / 1024 / 1024)
end
local cut = blocks.fit

function M.key(x) return "session:" .. x.provider .. ":" .. x.id end
function M.name(x) return (x.alias or "") ~= "" and x.alias or x.title or x.id end
local function matches(x, filter)
  local hay = table.concat({ x.alias or "", x.title or "", x.preview or "", x.branch or "", x.provider or "", x.cwd or "", x.id }, " "):lower()
  for word in filter:lower():gmatch("%S+") do if not hay:find(word, 1, true) then return false end end
  return true
end
-- the path below the folder one is in ("": that folder itself), or nil. Of home only home itself, or it would be everything
local function under(s, cwd)
  for _, d in ipairs(s.here) do
    if cwd == d then return "" end
    if s.here[1] ~= s.home and d ~= "/" and vim.startswith(cwd or "", d .. "/") then return cwd:sub(#d + 2) end
  end
end

-- { { title, sessions }, … }, each by last use; and how many there are
function M.sections(s)
  local pinned, near, far, parked = {}, {}, {}, {}
  for _, x in ipairs(s.sessions) do
    if matches(x, s.filter) then table.insert(x.parked and parked or x.pinned and pinned or under(s, x.cwd) and near or far, x) end
  end
  local out = {}
  for _, p in ipairs({ { "★ Pinned", pinned }, { "Here · " .. short(s.here[1], s.home), near }, { "Everywhere else", far }, { "Parked", (s.parked or s.filter ~= "") and parked or {} } }) do
    if #p[2] > 0 then out[#out + 1] = p end
  end
  return out
end

function M.describe(s)
  local nodes, wide = {}, math.max(40, math.min(108, s.width - 4))
  local function add(id, parts, more) nodes[#nodes + 1] = vim.tbl_extend("force", { set = id, kind = "line", parts = parts }, more or {}) end
  local function dim(id, text, more) add(id, { { "  " }, { text, "HellionDim" } }, more) end
  local function choices(key)
    local p = s.prompt
    if not p or p.key ~= key then return end
    if p.warning then add("warning", { { "      " }, { cut(p.warning, wide - 6), p.warn_hl or "HellionWarn" } }) end
    for i, o in ipairs(p.options) do
      if i == p.sel then add("choice:" .. i, { { "      " }, { "❯ " .. i .. ". " .. o.label, "HellionPick" } }, { band = { "HellionPick" } })
      else add("choice:" .. i, { { "        " }, { i .. ". ", "HellionDim" }, { o.label, "HellionText" } }) end
    end
    add("below", { { "" } })
  end

  add("new", { { "  " }, { "+ New session", "HellionToolName" }, { "   " }, { "claude · agy · codex", "HellionDim" } }, { gap = 1 })
  choices("new")
  local sections = M.sections(s)
  if s.loading and #s.sessions == 0 then dim("loading", "loading sessions…", { gap = 1 })
  elseif #sections == 0 then dim("none", "no matching sessions", { gap = 1 }) end
  for _, p in ipairs(sections) do
    add("section:" .. p[1], { { "  " }, { p[1], "HellionHeading" } }, { gap = 1 })
    for _, x in ipairs(p[2]) do
      local id, now = M.key(x), x.id == s.current
      local live = not now and s.live[x.id] or nil
      local icon = x.pinned and { "★", "HellionHeading" } or live and { "●", "HellionToolDone" } or { x.parked and "◌" or "○", "HellionDim" }
      add(id, { { now and "▸ " or "  ", "HellionHeading" }, icon, { " " }, { cut(M.name(x), wide - 6), now and "HellionBold" or x.parked and "HellionDim" or "HellionText" } })
      local about = { x.provider }
      for _, t in ipairs({ age(x.mtime, s.now), size(x.size), under(s, x.cwd) == "" and "" or under(s, x.cwd) and "./" .. under(s, x.cwd) or short(x.cwd, s.home), x.branch or "" }) do if t ~= "" then about[#about + 1] = t end end
      local facts, tag = table.concat(about, " · "), live and " · live (" .. (live.status or "open") .. ")" or ""
      local asked = (x.preview or "") ~= "" and x.preview ~= x.title and " · “" .. x.preview .. "”" or ""
      local text = cut(facts .. tag .. asked, wide - 4)
      local from, to = live and #facts + #" · " or #text, #facts + #tag
      add(id .. "/about", { { "    " }, { text:sub(1, from), "HellionDim" }, { text:sub(from + 1, to), "HellionWarn" }, { text:sub(math.max(from, to) + 1), "HellionDim" } })
      choices(id)
    end
  end
  if s.help then for i, k in ipairs(KEYS) do dim("key:" .. i, ("%-10s %s"):format(k[1], k[2]), { gap = i == 1 and 1 or 0 }) end
  else dim("keys", "? keys", { gap = 1 }) end
  return nodes
end

function M.line(s)
  return table.concat({ "%#HellionRule#── %#HellionHeading#Hellion sessions", s.filter ~= "" and "%#HellionDim# · /" .. s.filter:gsub("%%", "%%%%") or "", s.parked and "%#HellionDim# · parked" or "",
    s.more and "%#HellionDim# · loading agy…" or "", " %#HellionRule#%=%#HellionDim#" .. #s.sessions .. " sessions · ? keys %#HellionRule#──" })
end
return M

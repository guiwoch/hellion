-- The line between a conversation and the box: facts about the session. Plain data in, a 'statusline' out.
-- facts: { name, folder, branch, model, effort, fast, context = percent, limits = { { "5h", percent, resets }, … },
--   account = { name, short, email, usual }, agents, shells = how many run beside it, sign = the one that turns meanwhile }; width(text) -> cells; at = "12/345"; now
local M = {}

local function level(p) return p >= 80 and "HellionToolError" or p >= 50 and "HellionHeading" or "HellionDim" end
local function resets(at, now)
  if not at or at <= now then return "" end
  return " ↻" .. os.date(at - now < 86400 and "%H:%M" or "%a", at)
end

-- squeeze: 0 all; then less and less
local function parts_of(f, named, squeeze, now)
  local out = {}
  local function add(...) -- text, highlight, …: one fact
    if #out > 0 then vim.list_extend(out, { " · ", "HellionRule" }) end
    vim.list_extend(out, { ... })
  end
  if named and f.name then add(f.name, "HellionNote") end
  if f.folder and squeeze < 2 then
    add(f.folder:match("([^/]+)/*$") or "/", "HellionBullet", (f.branch or "") ~= "" and " (" .. f.branch .. ")" or "", "HellionDim")
  end
  if f.model then add(f.model, "HellionToolName", squeeze < 1 and f.effort and " " .. f.effort or "", "HellionDim", f.fast and " fast" or "", "HellionHeading") end
  if f.context then
    local n = squeeze < 2 and math.max(0, math.min(8, math.floor(f.context / 12.5 + 0.5))) or 0
    add("ctx ", "HellionDim", ("━"):rep(n), level(f.context), squeeze < 2 and ("─"):rep(8 - n) or "", "HellionRule", (" %d%%"):format(f.context), level(f.context))
  end
  if squeeze < 4 then
    for _, l in ipairs(f.limits or {}) do add(l[1] .. " ", "HellionDim", ("%d%%"):format(l[2]), level(l[2]), squeeze < 1 and resets(l[3], now) or "", "HellionDim") end
  end
  local a = squeeze < 3 and f.account
  if a then
    local hl = a.usual and "HellionNote" or "HellionHeading"
    if squeeze >= 1 then add(a.short or a.name, hl)
    elseif a.usual then add(a.email or a.name, hl)
    else add(a.name, hl, a.email and " (" .. a.email .. ")" or "", "HellionDim") end
  end
  return out
end

local function beside(f)
  local t = {}
  for _, x in ipairs({ { f.agents or 0, "agent" }, { f.shells or 0, "shell" } }) do if x[1] > 0 then t[#t + 1] = x[1] .. " " .. x[2] .. (x[1] == 1 and "" or "s") end end
  return #t > 0 and { " " .. (f.sign and f.sign .. " " or "") .. table.concat(t, " · ") .. " ", "HellionShell", "<leader>at ", "HellionDim" } or {}
end

function M.line(f, cols, at, now, width)
  local parts, badge = nil, beside(f)
  local own = width("─  ·  ──" .. at) -- (the line's own signs, below)
  for i = 1, #badge, 2 do own = own + width(badge[i]) end
  for _, try in ipairs({ { true, 0 }, { false, 0 }, { false, 1 }, { false, 2 }, { false, 3 }, { false, 4 } }) do
    parts = parts_of(f, try[1], try[2], now)
    local n = own
    for i = 1, #parts, 2 do n = n + width(parts[i]) end
    if n + 2 <= cols then break end
  end
  local out = { "%#HellionRule#─" }
  local function put(t) for i = 1, #t, 2 do if t[i] ~= "" then out[#out + 1] = "%#" .. t[i + 1] .. "#" .. t[i]:gsub("%%", "%%%%") end end end
  put(badge) out[#out + 1] = " %#HellionRule#%=" put(parts)
  out[#out + 1] = (#parts > 0 and "%#HellionRule# · " or "") .. "%#HellionDim#%l/%L %#HellionRule#──"
  return table.concat(out)
end

return M

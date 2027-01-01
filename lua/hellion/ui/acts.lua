-- What keys do to what is seen of a conversation. Plain data in, plain data out.
-- s: see conversation.lua. id: of a node there; what comes after "/" is a part of it.
local turns_of = require("hellion.ui.turns")
local M = {}

-- id -> its item, the turn it is in, the work block it is in (an id), or is
function M.find(s, id)
  id = (id or ""):gsub("/.*", "")
  for _, t in ipairs(turns_of(s.items)) do
    if t.first and t.first.id == id then return t.first, t end
    for _, seg in ipairs(t.segs) do
      if seg.id == id then return nil, t, seg.id end
      for _, it in ipairs(seg.work or { seg.item }) do if it.id == id then return it, t, seg.id end end
    end
  end
  for _, it in ipairs(s.items) do if it.id == id then return it end end
end

local function flip(t, id) t[id] = not t[id] or nil end

-- Opens or closes what this is, or what it is part of. mark: of the row (see look.lua). Changes s; returns where the cursor belongs.
function M.toggle(s, id, mark)
  local it, turn, block = M.find(s, id)
  if it and mark and mark.quote then
    s.quotes[it.id] = s.quotes[it.id] or {}
    flip(s.quotes[it.id], mark.quote)
    return nil
  end
  if it and (it.kind == "tool" or it.kind == "thought" or it.kind == "compact") then flip(s.open, it.id) return it.id end
  if block then flip(s.open, block) return block end
  if not turn then return nil end
  if turn.first then flip(s.closed, turn.id) return turn.id end
end

-- how: "work" (every block shut), "work_open", "turns" (only what you said), "open" (all), "reset". Returns where the cursor belongs.
function M.fold_all(s, how, id)
  local _, turn, block = M.find(s, id)
  local function blocks(open)
    for _, t in ipairs(turns_of(s.items)) do for _, seg in ipairs(t.segs) do if seg.work then s.open[seg.id] = open end end end
  end
  if how == "work" then s.open = {} return block
  elseif how == "work_open" then blocks(true) return block end
  s.closed = {}
  if how == "turns" then for _, t in ipairs(turns_of(s.items)) do if t.first then s.closed[t.id] = true end end
  elseif how == "open" then blocks(true)
  else s.open = {} end
  return turn and turn.first and turn.id or nil
end

-- what is copied of a whole item, and what to call it
function M.text(s, id)
  local it, turn = M.find(s, id)
  local parts = {}
  if it and it.kind == "tool" then
    for _, x in ipairs({ it.input or {}, it.output or {} }) do if (x.body or "") ~= "" then parts[#parts + 1] = x.body end end
    return table.concat(parts, "\n\n"), it.name
  elseif it and it.kind == "thought" then return it.text, "thought"
  elseif it and (it.kind == "user" or it.kind == "queued" or it.kind == "pending") then return it.text, "your message" end
  for _, x in ipairs(turn and turn.body or {}) do if x.kind == "text" then parts[#parts + 1] = x.text end end
  if #parts > 0 then return table.concat(parts, "\n\n"), "answer" end
end

return M

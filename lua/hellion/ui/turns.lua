-- A session's items as turns: { id, first (what began it, or nil), segs }.
-- segs: { item } or { work = { items }, id }. A turn has one work block: its calls, thoughts and
-- what was said between them. What is said after the last call is the answer and stays outside,
-- as does an approval still waiting. A question splits the turn, so it and what leads to it stay in sight.
local function is_work(it)
  return it.kind == "tool" and (not it.ask or it.ask.permission and it.output ~= nil)
    or it.kind == "thought" or it.kind == "task" and it.inline
end

local function split(turn, part, segs)
  local last, block, calls, inside = 0, {}, 0, {}
  for i, it in ipairs(part) do if is_work(it) then last = i end end
  for i, it in ipairs(part) do
    if is_work(it) or i < last and it.kind == "text" and not it.summary then
      block[#block + 1] = it
      if it.kind == "tool" and not it.ask then calls = calls + 1 end
    end
  end
  if calls > 0 and #block > 1 then for _, it in ipairs(block) do inside[it] = true end end
  local placed = false
  for _, it in ipairs(part) do
    if not inside[it] then segs[#segs + 1] = { item = it }
    elseif not placed then
      placed, turn.blocks = true, turn.blocks + 1
      segs[#segs + 1] = { work = block, id = "work:" .. turn.id .. (turn.blocks > 1 and ":" .. turn.blocks or "") }
    end
  end
end

local STARTS = { user = true, queued = true, compact = true }

return function(items)
  local turns, cur = {}, nil
  for _, it in ipairs(items) do
    if STARTS[it.kind] or it.kind == "task" and not it.inline then
      cur = { id = it.id, first = it, body = {}, blocks = 0 }
      turns[#turns + 1] = cur
    elseif it.kind ~= "pending" then
      if not cur then cur = { id = "start", body = {}, blocks = 0 } turns[1] = cur end
      table.insert(cur.body, it)
    end
  end
  for _, t in ipairs(turns) do
    local part = {}
    t.segs = {}
    for _, it in ipairs(t.body) do
      if it.kind == "tool" and it.ask and not it.ask.permission then
        split(t, part, t.segs)
        t.segs[#t.segs + 1] = { item = it }
        part = {}
      else part[#part + 1] = it end
    end
    split(t, part, t.segs)
  end
  return turns
end

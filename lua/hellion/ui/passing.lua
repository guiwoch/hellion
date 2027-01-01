-- In what way each change is seen: adds `how` to what sync found. Plain data in, plain data out.
-- act: "toggle" when somebody opened or closed something; nil when the conversation itself went on.
--
-- A node may say: turn = how its own rows change when it is toggled; running = true while it is at work;
-- call = true for what joins a step; step = what a folded block shows now.
return function(changes, before, after, act)
  local was, now = {}, {}
  for _, x in ipairs(before) do was[x.set] = x end
  for _, x in ipairs(after) do now[x.set] = x end
  local answers = {} -- what a block's step gave way to
  for id, x in pairs(now) do
    local o = was[id]
    if o and o.step and x.step and o.step ~= x.step then answers[x.step] = true end
  end
  local function how(c)
    local id = c.set or c.remove
    local o, x = was[id], now[id]
    if c.append then return nil end
    if act == "toggle" then return { rows = "roll", change = x and x.turn } end
    if o and x and o.running and not x.running then return { change = "hellion.done" } end
    local in_sight = x and not x.hidden and (not o or o.hidden)
    local block = (x or o) and (x or o).under
    local a, b = was[block or ""], now[block or ""]
    if b and b.step then
      if in_sight and x.call then return "join" end -- (waits until what led to it is there)
      if a and a.step and a.step ~= b.step then return "swap" end
      return nil
    end
    if in_sight and answers[id] then return "swap" end
    if not o and x and x.call then return "come" end
  end
  for i, c in ipairs(changes) do
    local h = how(c)
    if h then changes[i] = vim.tbl_extend("force", c, { how = h }) end
  end
  return changes
end

-- From the nodes that were to the nodes that should be: the changes in between, for doc:apply.
-- before, after: lists of { set = id, under, … }, each before what is under it.
return function(before, after)
  local was, now, out, moved = {}, {}, {}, {}
  for _, x in ipairs(before) do was[x.set] = x end
  for _, x in ipairs(after) do now[x.set] = x end
  -- what stays must stay in the same order, else it is taken out and put in again
  local function order(list, other)
    local t = {}
    for _, x in ipairs(list) do
      local o = other[x.set]
      if o and o.under == x.under then local k = x.under or "" t[k] = t[k] or {} table.insert(t[k], x.set) end
    end
    return t
  end
  local a, b = order(before, now), order(after, was)
  for parent, list in pairs(b) do
    if not vim.deep_equal(list, a[parent]) then for _, id in ipairs(list) do moved[id] = true end end
  end
  local gone = {}
  for _, x in ipairs(before) do
    local y = now[x.set]
    if x.under and gone[x.under] then gone[x.set] = true
    elseif not y or y.under ~= x.under or moved[x.set] or y.kind ~= x.kind then
      gone[x.set] = true
      out[#out + 1] = { remove = x.set }
    end
  end
  -- (from the end, to know what each new one comes before)
  local nxt, place = {}, {}
  for i = #after, 1, -1 do
    local x = after[i]
    local k = x.under or ""
    local kept = was[x.set] and not gone[x.set]
    if not kept then place[x.set] = nxt[k] end
    if kept then nxt[k] = x.set end
  end
  for _, x in ipairs(after) do
    local o = was[x.set]
    if not o or gone[x.set] then
      out[#out + 1] = place[x.set] and vim.tbl_extend("force", x, { before = place[x.set] }) or x
    else
      local c
      for k, v in pairs(x) do
        if k ~= "under" and k ~= "set" and not vim.deep_equal(v, o[k]) then
          if k == "text" and type(v) == "string" and type(o.text) == "string" and #v > #o.text and vim.startswith(v, o.text) then
            out[#out + 1] = { append = x.set, text = v:sub(#o.text + 1) }
          else c = c or { set = x.set } c[k] = v end
        end
      end
      for k in pairs(o) do if x[k] == nil and k ~= "under" then c = c or { set = x.set } c[k] = vim.NIL end end
      if c then out[#out + 1] = c end
    end
  end
  return out
end

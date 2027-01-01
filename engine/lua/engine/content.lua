-- The tree of nodes: the only place content lives. Changes come in as data; whoever
-- listens (one flow per view) is told what each did. Knows no window and no width.
local C = {}
C.__index = C

-- listeners get: added(n) removing(n) grew(n, text) changed(n) folded(n)
function C.new()
  local root = { id = "", kids = {}, open = true, depth = -1, indent = 0, data = {} }
  return setmetatable({ root = root, nodes = {}, listeners = {}, waiting = {} }, C)
end

local function tell(self, what, n, x) for _, l in ipairs(self.listeners) do l[what](l, n, x) end end

-- the whole text, also what isn't shown yet
function C.text(n)
  if not n.pieces then return n.data.text or "" end
  if #n.pieces > 1 then n.pieces = { table.concat(n.pieces) } end
  return (n.pieces[1] or "") .. (n.wait and table.concat(n.wait.pieces) or "")
end
-- the text as far as it is shown
function C.shown(n)
  if not n.pieces then return n.data.text or "" end
  if #n.pieces > 1 then n.pieces = { table.concat(n.pieces) } end
  return n.pieces[1] or ""
end

-- text let out since the listeners were last told
local function deliver(self)
  local g = self.grown
  if not g then return end
  self.grown = nil
  for _, n in ipairs(g) do
    local s = table.concat(n.grown)
    n.grown = nil
    if s ~= "" then tell(self, "grew", n, s) end
  end
end

local function let_out(self, n, s)
  n.pieces = n.pieces or { n.data.text or "" }
  n.pieces[#n.pieces + 1] = s
  if #n.pieces > 64 then n.pieces = { table.concat(n.pieces) } end
  if not n.grown then
    n.grown = {}
    self.grown = self.grown or {}
    table.insert(self.grown, n)
  end
  table.insert(n.grown, s)
end

-- how far in a node's rows begin: its own `indent` on top of what it is under
local function indent(self, n)
  local was = n.indent
  n.indent = n.parent.indent + (n.data.indent or 0)
  local moved = was ~= nil and was ~= n.indent
  if moved then tell(self, "changed", n) end
  if was ~= n.indent then for _, k in ipairs(n.kids) do indent(self, k) end end
  return moved
end

local function touch_kids(self, n)
  for _, k in ipairs(n.kids) do
    if not k.hidden then tell(self, "changed", k) end
    touch_kids(self, k)
  end
end

-- The lines drawn beside a node by what it is under: { column, text, highlight, … }. lit, its: the lines of node
-- `lit` have highlight `its`.
function C.guides(n, lit, its)
  local out
  local p = n.parent
  while p and p.parent do
    local g = p.data.guide
    if g then out = out or {} vim.list_extend(out, { p.indent + (g[3] or 0), g[1], p == lit and its or g[2] }) end
    p = p.parent
  end
  return out
end

local OWN = { how = true, set = true, append = true, remove = true, under = true, before = true }

local function place(self, n, c)
  local kids, at = n.parent.kids, nil
  if c.before then for i, k in ipairs(kids) do if k.id == c.before then at = i break end end
    if not at then return ("no %q beside it"):format(c.before) end end
  table.insert(kids, at or #kids + 1, n)
end

local function set(self, c)
  local n = self.nodes[c.set]
  if not n then
    if not c.kind then return "no such node" end
    local p = c.under and self.nodes[c.under] or not c.under and self.root
    if not p then return ("no %q to be under"):format(c.under) end
    n = { id = c.set, kind = c.kind, parent = p, kids = {}, depth = p.depth + 1, data = {}, open = c.open ~= false, hidden = c.hidden or false }
    for k, x in pairs(c) do if not OWN[k] then n.data[k] = x end end
    local err = place(self, n, c)
    if err then return err end
    self.nodes[n.id] = n
    indent(self, n)
    tell(self, "added", n)
    return
  end
  local redo, guide_changed = false, false
  for k, x in pairs(c) do
    if x == vim.NIL then x = nil end -- (takes a field away)
    if not OWN[k] and k ~= "open" and k ~= "hidden" and not vim.deep_equal(n.data[k], x) then
      n.data[k] = x
      redo = true
      if k == "text" then
        n.pieces, n.wait = nil, nil
        self.waiting[n] = nil
      elseif k == "kind" then n.kind = x
      elseif k == "guide" then guide_changed = true end
    end
  end
  local hiding = c.hidden == true and not n.hidden
  if redo then
    local moved = indent(self, n)
    if not moved and not hiding then tell(self, "changed", n) end
    if guide_changed and not hiding then touch_kids(self, n) end
  end
  if c.hidden ~= nil and c.hidden ~= n.hidden then
    if c.hidden then tell(self, "removing", n) end
    n.hidden = c.hidden
    if not c.hidden then tell(self, "added", n) end
  end
  if c.open ~= nil and c.open ~= n.open then
    n.open = c.open
    tell(self, "folded", n)
  end
end

local function append(self, c)
  local n = self.nodes[c.append]
  if not n then return "no such node" end
  if n.data.pace then
    n.pieces = n.pieces or { n.data.text or "" }
    n.wait = n.wait or { pieces = {}, size = 0 }
    table.insert(n.wait.pieces, c.text)
    n.wait.size = n.wait.size + #c.text
    self.waiting[n] = true
  else let_out(self, n, c.text) end
end

local function drop(self, n)
  self.nodes[n.id], self.waiting[n], n.gone = nil, nil, true
  for _, k in ipairs(n.kids) do drop(self, k) end
end

local function remove(self, c)
  local n = self.nodes[c.remove]
  if not n then return "no such node" end
  tell(self, "removing", n)
  for i, k in ipairs(n.parent.kids) do if k == n then table.remove(n.parent.kids, i) break end end
  drop(self, n)
end

-- Returns what was refused, as { change, why }: a wrong change harms no other.
function C:apply(changes)
  local refused = {}
  for _, c in ipairs(changes) do
    self.how = c.how -- (in what way it is to be seen, for who listens)
    local why
    if c.append then
      if type(c.text) ~= "string" then why = "no text" else why = append(self, c) end
    else
      deliver(self)
      if c.set then why = set(self, c) elseif c.remove then why = remove(self, c) else why = "neither set, append nor remove" end
    end
    if why then refused[#refused + 1] = { change = c, why = why } end
  end
  self.how = nil
  return refused
end

-- let out waiting text; how_much(n, bytes waiting) says how many bytes
function C:release(how_much)
  for n in pairs(self.waiting) do
    local w = n.wait
    local all = table.concat(w.pieces)
    local k = math.min(#all, how_much(n, all))
    if k > 0 then let_out(self, n, all:sub(1, k)) end
    if k == #all then n.wait, self.waiting[n] = nil, nil
    else w.pieces, w.size = { all:sub(k + 1) }, #all - k end
  end
  deliver(self)
end

return C

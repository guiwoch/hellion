-- Keys in one window, by node. Never acts, only tells: { action, node, data, key }.
local I = {}
I.__index = I

-- at(): the node under the cursor. opts: keys { lhs = action } for the whole window, on(event)
function I.new(buf, at, opts)
  local self = setmetatable({ buf = buf, at = at, keys = opts.keys or {}, on = opts.on, known = {} }, I)
  self:learn(self.keys)
  return self
end

function I:learn(keys)
  for lhs in pairs(keys or {}) do
    if not self.known[lhs] then
      self.known[lhs] = true
      vim.keymap.set("n", lhs, function() self:press(lhs) end, { buffer = self.buf, nowait = true })
    end
  end
end

-- the closest node that knows the key, then the window, then what nvim does with it
function I:press(lhs)
  local n = self.at()
  local x = n
  while x and x.parent and not (x.data.keys and x.data.keys[lhs]) do x = x.parent end
  local own = x and x.parent and x.data.keys[lhs]
  local action = own or self.keys[lhs]
  if not action then return vim.api.nvim_feedkeys(vim.keycode(lhs), "n", false) end
  n = own and x or n
  if self.on then self.on({ action = action, node = n and n.id, data = n and n.data, key = lhs }) end
end
return I

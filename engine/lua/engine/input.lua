-- Keys in one window, by node. Never acts, only tells: { action, node, data, key, mark, col }. When told `false`, the key does what it always does.
local I = {}
I.__index = I

local HORIZONTAL = { "<ScrollWheelLeft>", "<ScrollWheelRight>", "<S-ScrollWheelLeft>", "<S-ScrollWheelRight>", "<C-ScrollWheelLeft>", "<C-ScrollWheelRight>", "<S-ScrollWheelUp>", "<S-ScrollWheelDown>" }

-- at(): the node under the cursor, the mark of its row there, the column. opts: keys { lhs = action } for normal mode, vkeys { lhs = action } for visual mode, says { action = what it does } for key help, on(event)
function I.new(buf, at, opts)
  local self = setmetatable({ buf = buf, at = at, keys = opts.keys or {}, vkeys = opts.vkeys or {}, on = opts.on, says = opts.says or {}, known = {} }, I)
  for _, lhs in ipairs(HORIZONTAL) do vim.keymap.set({ "n", "x", "o", "i" }, lhs, "<Nop>", { buffer = buf, silent = true }) end
  self:learn(self.keys)
  for lhs, action in pairs(self.vkeys) do
    vim.keymap.set("x", lhs, function() self:press(lhs, action, { mode = vim.fn.mode(), p1 = vim.fn.getpos("v"), p2 = vim.fn.getpos(".") }) end,
      { buffer = buf, nowait = true, desc = self.says[action] })
  end
  return self
end

function I:learn(keys)
  for lhs, action in pairs(keys or {}) do
    if not self.known[lhs] then
      self.known[lhs] = true
      vim.keymap.set("n", lhs, function() self:press(lhs) end, { buffer = self.buf, nowait = true, desc = self.says[action] })
    end
  end
end

-- the closest node that knows the key, then the window, then what nvim does with it
function I:press(lhs, forced, visual)
  local n, mark, col = self.at()
  local x = n
  while x and x.parent and not (x.data.keys and x.data.keys[lhs]) do x = x.parent end
  local own = not visual and x and x.parent and x.data.keys[lhs]
  local action = forced or own or self.keys[lhs]
  local function pass() vim.api.nvim_feedkeys(vim.v.count > 0 and vim.v.count .. vim.keycode(lhs) or vim.keycode(lhs), "n", false) end
  if not action then return pass() end
  n = own and x or n
  if self.on and self.on({ action = action, node = n and n.id, data = n and n.data, key = lhs, mark = mark, col = col, visual = visual }) == false then pass() end
end
return I

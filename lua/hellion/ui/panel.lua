-- A list at the end of a conversation to pick from: model, mode, sessions … Plain data in, plain data out.
-- s.panel: { into = id: in that message of the conversation and not at the end (then also: label, said beside its time, and notes, see rewind.lua),
--   title, items = { { label, desc, current } }, sel, more (said before the keys), extra = parts of a last row, side = what ← → change, usage = true: only to look at,
--   and for window.lua: pick(i), step(by), closed() }
local look = require("hellion.ui.look")
local M = {}
local KEYS = { ["<CR>"] = "pick", ["<Left>"] = "side back", ["<Right>"] = "side on", h = "side back", l = "side on" }
for i = 1, 9 do KEYS[tostring(i)] = "pick " .. i end

function M.describe(s)
  local p = s.panel
  if not p or p.into then return nil end
  local foot = p.usage and "Esc close" or ("j/k move · <CR>/1-9 pick · %sEsc close"):format(p.side and "←/→ " .. p.side .. " · " or "")
  return { set = "panel", kind = "hellion.panel", indent = look.IN, bar = "HellionUserBar", gap = 1, title = p.title, foot = (p.more and p.more .. " · " or "") .. foot,
    items = vim.tbl_map(function(x) return { label = x.label, desc = x.desc, current = x.current, used = x.used } end, p.items), sel = p.sel, usage = p.usage, extra = p.extra, keys = not p.usage and KEYS or nil }
end
-- the same inside a message: what its node says more
function M.inside(s, id)
  local p = s.panel
  if not p or p.into ~= id then return nil end
  return { items = vim.tbl_map(function(x) return x.label end, p.items), sel = p.sel, notes = p.notes }, p.label, KEYS
end
return M

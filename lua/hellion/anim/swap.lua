-- Swap: a slot that shows one thing at a time and changes it as a whole. When
-- what it shows changes (a new key), the old rows fade out, then the new rows
-- fade in. The height changes at the midpoint, while the slot is blank, so
-- nothing visibly jumps. Changes under the same key apply at once.
--
--   rows = S.anim.swap.show(S, slot, key, rows)   -- what to draw this frame
--   rows = S.anim.swap.held(S, slot)              -- keep showing what it shows
--
-- The first sighting of a slot draws at once (a resumed history does not
-- animate). Implements the anim effect contract: tick(S, cfg, now), reset(S).
local color = require("hellion.anim.color")

local M = {}

local function cfg_of(S)
  local cfg = S.anim and S.anim.cfg
  return cfg and cfg.enabled and cfg or nil
end

local function at(rows, t)
  rows = rows or {}
  if t >= 1 then return rows end
  if not color.R.text_fade then color.setup() end
  local hl = color.pick(color.R.text_fade, t)
  local out = {}
  for i, r in ipairs(rows) do
    local c = {}
    for k, v in pairs(r) do if k ~= "sig" then c[k] = v end end
    c.hls = vim.list_extend({}, r.hls or {})
    if hl and c.text and #c.text > 0 then c.hls[#c.hls + 1] = { 0, #c.text, hl, 160 } end
    -- a blank-looking row keeps its place but drops its tail and images
    if t <= 0 then c.tail, c.imgs = nil, nil end
    out[i] = c
  end
  return out
end

local function frame(s)
  if not s.t0 then return s.rows end
  local t = color.clamp((vim.uv.now() - s.t0) / math.max(1, s.dur), 0, 1)
  if t >= 1 then
    s.t0, s.from = nil, nil
    return s.rows
  end
  if t < 0.5 then return at(s.from, 1 - color.ease.in_out_cubic(t * 2)) end
  return at(s.rows, color.ease.in_out_cubic((t - 0.5) * 2))
end

function M.show(S, slot, key, rows)
  S.swaps = S.swaps or {}
  local s = S.swaps[slot]
  if not s then
    s = { key = key, rows = rows }
    S.swaps[slot] = s
    return rows
  end
  if s.key ~= key then
    local cfg = cfg_of(S)
    if cfg then
      -- (mid-swap, it fades out from what is on screen now)
      s.from = s.t0 and frame(s) or s.rows
      s.t0, s.dur = vim.uv.now(), cfg.dur(cfg.swap.ms)
      if S.anim_wake then vim.schedule(S.anim_wake) end
    end
    s.key = key
  end
  s.rows = rows
  return frame(s)
end

function M.held(S, slot)
  local s = S.swaps and S.swaps[slot]
  return s and frame(s) or nil
end

function M.key(S, slot)
  local s = S.swaps and S.swaps[slot]
  return s and s.key
end

function M.active(S, slot)
  local s = S.swaps and S.swaps[slot]
  return s and s.t0 ~= nil
end

function M.tick(S, _, now)
  local busy = false
  for _, s in pairs(S.swaps or {}) do
    if s.t0 then
      if now - s.t0 >= s.dur then s.t0, s.from = nil, nil end
      busy = true
    end
  end
  return busy, busy
end

function M.reset(S)
  for _, s in pairs(S.swaps or {}) do s.t0, s.from = nil, nil end
end

return M

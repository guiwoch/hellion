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

-- Fades: every colour in a row goes from the row's own background to itself,
-- in STEPS steps, so at 0 the text is truly gone and at STEPS it is as drawn.
local STEPS = 16
local ramps = {}

local function hex(n) return n and ("#%06x"):format(n) or nil end
local function hl_of(name)
  local ok, h = pcall(vim.api.nvim_get_hl, 0, { name = name, link = false })
  return ok and h or {}
end

local function ramp_for(group, bg)
  local key = group .. bg
  if ramps[key] then return ramps[key] end
  local h = hl_of(group)
  local fg = hex(h.fg) or hex(hl_of("HellionText").fg) or "#e4e4ef"
  local id = 0
  for _ in pairs(ramps) do id = id + 1 end
  local r = {}
  for i = 0, STEPS do
    local name = ("HellionSwap%d_%d"):format(id, i)
    vim.api.nvim_set_hl(0, name, { fg = color.lerp_hex(bg, fg, i / STEPS), bg = hex(h.bg),
      bold = h.bold, italic = h.italic, underline = h.underline, strikethrough = h.strikethrough })
    r[i] = name
  end
  ramps[key] = r
  return r
end

-- (a colorscheme or palette change makes new ramps)
function M.forget_colors() ramps = {} end

-- rows at t of the way from gone (0) to as drawn (1)
function M.at(rows, t)
  rows = rows or {}
  if t >= 1 then return rows end
  local step = math.floor(color.clamp(t, 0, 1) * STEPS + 0.5)
  local page = hex(hl_of("Normal").bg) or "#181818"
  local band = hex(hl_of("HellionWorkBand").bg) or page
  local out = {}
  for i, r in ipairs(rows) do
    local c = {}
    for k, v in pairs(r) do if k ~= "sig" then c[k] = v end end
    local bg = r.band and band or page
    c.hls = {}
    if c.text and #c.text > 0 then
      c.hls[1] = { 0, #c.text, ramp_for("HellionText", bg)[step], 90 }
    end
    for _, h in ipairs(r.hls or {}) do
      c.hls[#c.hls + 1] = { h[1], h[2], ramp_for(h[3], bg)[step], h[4] }
    end
    if r.tail then
      c.tail = {}
      for k, chunk in ipairs(r.tail) do c.tail[k] = { chunk[1], ramp_for(chunk[2], bg)[step] } end
    end
    if step == 0 then c.imgs = nil end
    out[i] = c
  end
  return out
end

local function frame(s)
  if not s.t0 then return s.rows end
  local t = color.clamp((vim.uv.now() - s.t0) / math.max(1, s.dur), 0, 1)
  -- (only tick ends a swap: it redraws then, for what waits on the end)
  if t >= 1 then return s.rows end
  if t < 0.5 then return M.at(s.from, 1 - color.ease.in_out_cubic(t * 2)) end
  return M.at(s.rows, color.ease.in_out_cubic((t - 0.5) * 2))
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

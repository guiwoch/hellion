-- The folded work block's step swap. A step is a narration and the tools
-- under it. When new text starts, the whole current step fades out in place
-- (the new text waits until it is gone, then streams where the step was), and
-- each tool that joins the step fades in.
-- Implements the anim effect contract: tick(S, cfg, now), reset(S).
local color = require("hellion.anim.color")

local M = {}

local function cfg_of(S)
  local cfg = S.anim and S.anim.cfg
  return cfg and cfg.enabled and cfg.fold.enabled
    and not (cfg.fold.scopes and cfg.fold.scopes.work == false) and cfg or nil
end

local function copy_row(r)
  local c = {}
  for k, v in pairs(r) do if k ~= "sig" then c[k] = v end end
  c.hls = vim.list_extend({}, r.hls or {})
  return c
end

-- r drawn at t of the way from the background to its own colours.
local function at(r, t)
  if t >= 1 then return r end
  if not color.R.text_fade then color.setup() end
  local c = copy_row(r)
  local hl = color.pick(color.R.text_fade, t)
  if hl and c.text and #c.text > 0 then c.hls[#c.hls + 1] = { 0, #c.text, hl, 160 } end
  return c
end

-- Remember the rows of the step a block shows, for its fade out.
function M.showing(S, g, rows)
  S.work_step = S.work_step or {}
  S.work_step[g] = rows
end

-- The step a block showed is gone (new text began): start its fade out.
-- Returns true while it is fading (the caller holds the new text back).
function M.leave(S, g)
  S.work_out = S.work_out or {}
  local cfg = cfg_of(S)
  local rows = S.work_step and S.work_step[g]
  if S.work_step then S.work_step[g] = nil end
  if cfg and rows and #rows > 0 and not S.work_out[g] then
    S.work_out[g] = { rows = rows, t0 = vim.uv.now(), dur = cfg.dur(cfg.work.out_ms) }
    if S.anim_wake then vim.schedule(S.anim_wake) end
  end
  return S.work_out[g] ~= nil
end

-- The fading rows of a block's old step, or nil once it is gone.
function M.out_rows(S, g)
  local f = S.work_out and S.work_out[g]
  if not f then return nil end
  local t = color.clamp((vim.uv.now() - f.t0) / math.max(1, f.dur), 0, 1)
  local out = {}
  for i, r in ipairs(f.rows) do out[i] = at(r, 1 - color.ease.in_out_cubic(t)) end
  return out
end

-- A row of item id, faded in from when it was first drawn (only while live).
function M.fade_in(S, id, r, live)
  S.work_in = S.work_in or {}
  local cfg = cfg_of(S)
  if not cfg then return r end
  local f = S.work_in[id]
  if not f then
    if not live then
      S.work_in[id] = { done = true }
      return r
    end
    f = { t0 = vim.uv.now(), dur = cfg.dur(cfg.work.in_ms) }
    S.work_in[id] = f
    if S.anim_wake then vim.schedule(S.anim_wake) end
  end
  if f.done then return r end
  local t = color.clamp((vim.uv.now() - f.t0) / math.max(1, f.dur), 0, 1)
  if t >= 1 then f.done = true; return r end
  return at(r, color.ease.out_cubic(t))
end

function M.tick(S, _, now)
  local busy = false
  for g, f in pairs(S.work_out or {}) do
    if now - f.t0 >= f.dur then S.work_out[g] = nil end
    busy = true
  end
  for _, f in pairs(S.work_in or {}) do
    if not f.done then busy = true end
  end
  return busy, busy and (next(S.work_out or {}) ~= nil or (function()
    for _, f in pairs(S.work_in or {}) do if not f.done then return true end end
    return false
  end)())
end

function M.reset(S)
  S.work_out, S.work_step = {}, {}
  for _, f in pairs(S.work_in or {}) do f.done = true end
end

return M

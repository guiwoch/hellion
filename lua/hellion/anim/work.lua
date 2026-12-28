-- The folded work block's tools: each one that joins the step on screen fades
-- in under the narration. They leave with the whole step (anim/swap.lua).
-- Implements the anim effect contract: tick(S, cfg, now), reset(S).
local color = require("hellion.anim.color")
local swap = require("hellion.anim.swap")

local M = {}

-- The rows of item id, faded in from when it was first drawn (only while live).
function M.fade_in(S, id, rows, live)
  S.work_in = S.work_in or {}
  local f = S.work_in[id]
  if not f then
    local cfg = S.anim and S.anim.cfg
    if not (live and cfg and cfg.enabled) then
      S.work_in[id] = { done = true }
      return rows
    end
    f = { t0 = vim.uv.now(), dur = cfg.dur(cfg.work.in_ms) }
    S.work_in[id] = f
    if S.anim_wake then vim.schedule(S.anim_wake) end
  end
  if f.done then return rows end
  local t = color.clamp((vim.uv.now() - f.t0) / math.max(1, f.dur), 0, 1)
  return swap.at(rows, color.ease.in_out_cubic(t))
end

function M.tick(S, _, now)
  local busy = false
  for _, f in pairs(S.work_in or {}) do
    if not f.done then
      f.done = now - f.t0 >= f.dur
      busy = true
    end
  end
  return busy, busy
end

function M.reset(S)
  for _, f in pairs(S.work_in or {}) do f.done = true end
end

return M

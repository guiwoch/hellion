-- The folded work block's story: when a new narration takes over, or the peek
-- of recent tools moves on, what leaves folds up into the block's header
-- (its rows collapse from the top and fade) instead of vanishing.
-- Implements the anim effect contract: tick(S, cfg, now), reset(S).
local color = require("hellion.anim.color")

local M = {}

local function on(S)
  local cfg = S.anim and S.anim.cfg
  return cfg and cfg.enabled and cfg.fold.enabled
    and not (cfg.fold.scopes and cfg.fold.scopes.work == false) and cfg or nil
end

-- shown: the ids the folded block shows now, in order; rows_of(id): the rows
-- each one had. Anything shown last time and gone now becomes a ghost.
function M.track(S, g, shown, rows_of)
  S.work_shown = S.work_shown or {}
  S.work_ghosts = S.work_ghosts or {}
  local before = S.work_shown[g]
  local now_set = {}
  for _, id in ipairs(shown) do now_set[id] = true end
  local cfg = before and on(S)
  if cfg then
    local list = S.work_ghosts[g] or {}
    local t0 = vim.uv.now()
    for _, id in ipairs(before.ids) do
      local rows = before.rows[id]
      if not now_set[id] and rows and #rows > 0 then
        list[#list + 1] = { id = id, rows = rows, t0 = t0, dur = cfg.dur(cfg.work.leave_ms) }
      end
    end
    if #list > 0 then
      S.work_ghosts[g] = list
      if S.anim_wake then vim.schedule(S.anim_wake) end
    end
  end
  local keep = {}
  for _, id in ipairs(shown) do keep[id] = rows_of(id) end
  S.work_shown[g] = { ids = shown, rows = keep }
end

-- Forget what the block showed (it was opened, or its turn closed): the next
-- folded build starts fresh rather than animating everything away.
function M.forget(S, g)
  if S.work_shown then S.work_shown[g] = nil end
  if S.work_ghosts then S.work_ghosts[g] = nil end
end

local function faded(r, t)
  if not color.R.text_fade then color.setup() end
  local copy = {}
  for k, v in pairs(r) do if k ~= "sig" then copy[k] = v end end
  copy.hls = vim.list_extend({}, r.hls or {})
  local hl = color.pick(color.R.text_fade, 1 - t)
  if hl and r.text and #r.text > 0 then copy.hls[#copy.hls + 1] = { 0, #r.text, hl, 150 } end
  return copy
end

-- The rows the block's leaving items still have, oldest first: each keeps its
-- bottom rows as it shrinks, so it reads as sliding up under the header.
function M.ghost_rows(S, g)
  local list = S.work_ghosts and S.work_ghosts[g]
  if not list then return {} end
  local out, now = {}, vim.uv.now()
  for _, gh in ipairs(list) do
    local t = color.clamp((now - gh.t0) / math.max(1, gh.dur), 0, 1)
    local e = color.ease.in_out_cubic(t)
    local n = math.ceil(#gh.rows * (1 - e))
    for i = #gh.rows - n + 1, #gh.rows do out[#out + 1] = faded(gh.rows[i], e) end
  end
  return out
end

function M.active(S, g)
  return S.work_ghosts and S.work_ghosts[g] ~= nil
end

function M.tick(S, _, now)
  if not S.work_ghosts or not next(S.work_ghosts) then return false, false end
  if not on(S) then
    S.work_ghosts = {}
    return true, false
  end
  for g, list in pairs(S.work_ghosts) do
    local live = {}
    for _, gh in ipairs(list) do
      if now - gh.t0 < gh.dur then live[#live + 1] = gh end
    end
    S.work_ghosts[g] = #live > 0 and live or nil
  end
  return true, next(S.work_ghosts) ~= nil
end

function M.reset(S)
  S.work_ghosts = {}
  S.work_shown = {}
end

return M

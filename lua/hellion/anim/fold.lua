-- Height-transition effect: animated fold/unfold for thoughts, tools, and work
-- groups, plus two-phase thought consolidation roll-up.
-- Implements the anim effect contract: tick(S, cfg, now), reset(S).
local color = require("hellion.anim.color")

local M = {}

local function clamp(x, lo, hi) return color.clamp(x, lo, hi) end

local function body_lines_of(S, key, is_group)
  local first = S.key_first and S.key_first[key]
  if not first then return 0 end
  local n, l = 0, first + 1
  while S.marks and S.marks[l] do
    if is_group then
      if S.marks[l].parent ~= key then break end
    else
      if S.marks[l].key ~= key then break end
    end
    n = n + 1
    l = l + 1
  end
  return n
end

-- Public API ------------------------------------------------------------------

function M.active(S, key)
  return S.folds and S.folds[key] or nil
end

function M.start(S, key, dir, from_n, to_n, opts)
  opts = opts or {}
  local cfg = S.anim and S.anim.cfg
  if not (cfg and cfg.enabled and cfg.fold.enabled) then
    M.cancel(S, key)
    return false
  end
  local scope = opts.scope or (opts.is_thought and "thought" or "tool")
  if cfg.fold.scopes and cfg.fold.scopes[scope] == false then
    M.cancel(S, key)
    return false
  end

  S.folds = S.folds or {}
  local existing = S.folds[key]
  if existing then from_n = existing.cur_n end
  if from_n == to_n and not opts.auto then
    S.folds[key] = nil
    return false
  end

  local now = vim.uv.now()
  local frame_ms = cfg.frame_ms()
  local dur = cfg.dur(opts.dur_ms or cfg.fold.manual_ms)
  local wave_ms = opts.auto and cfg.dur(opts.wave_ms or cfg.fold.auto_wave_ms) or 0
  local hold_ms = opts.auto and cfg.dur(opts.hold_ms or cfg.fold.auto_hold_ms or 0) or 0
  local init_t = opts.auto and 0 or clamp(frame_ms / math.max(1, dur), 0, 0.35)
  local init_e = opts.auto and 0 or color.ease.out_cubic(init_t)
  local init_n = (opts.auto or to_n < 0) and from_n
    or math.max(0, math.floor(from_n + (to_n - from_n) * init_e + 0.5))

  S.folds[key] = {
    dir = dir,
    start_ms = opts.auto and now or (now - frame_ms),
    dur_ms = dur,
    wave_ms = wave_ms,
    hold_ms = hold_ms,
    from_n = from_n,
    to_n = to_n,
    cur_n = init_n,
    progress = init_e,
    phase = (opts.auto and wave_ms > 0) and "wave" or "roll",
    wave_p = 0,
    wave_top = opts.wave_top,
    wave_bot = opts.wave_bot,
    is_thought = opts.is_thought or false,
    auto = opts.auto or false,
  }
  return true
end

-- High-level helper for manual <CR>/za toggles in init.lua.
function M.toggle(S, key, next_open, opts)
  opts = opts or {}
  local cur = body_lines_of(S, key, opts.is_group)
  if opts.is_thought and S.fading_thought == key then
    S.fading_thought = nil
  end
  if next_open then
    return M.start(S, key, "open", cur, -1, opts)
  elseif cur > 0 then
    return M.start(S, key, "close", cur, 0, opts)
  else
    M.cancel(S, key)
    return false
  end
end

function M.cancel(S, key)
  if S.folds then S.folds[key] = nil end
  if S.fading_thought == key then S.fading_thought = nil end
end

function M.clear(S)
  S.folds = {}
  S.fading_thought = nil
end

-- Render helpers (keeps animation math out of render.lua) ---------------------

function M.thought_head(S, item, open)
  local f = M.active(S, item.id)
  local closing_roll = f and f.dir == "close" and (not f.auto or f.phase == "roll")
  local show_closed = (not open) or (closing_roll and f.progress >= 0.4)
  local glyph = show_closed and "∴ " or "∵ "
  local preview_hl = nil
  if not open then
    preview_hl = "HellionNote"
  elseif closing_roll and f.progress >= 0.35 then
    local pt = (f.progress - 0.35) / 0.65
    preview_hl = color.pick(color.R.preview_fade, pt) or "HellionNote"
  end
  return glyph, preview_hl
end

local function soften_edge(S, r, is_thought, dir)
  local cfg = S.anim and S.anim.cfg
  if not (cfg and cfg.fold.edge_fade) then return r end
  if not (r and r.text and #r.text > 0) then return r end
  if not color.R.fold_edge_thought then color.setup() end
  local ramp = is_thought and color.R.fold_edge_thought or color.R.fold_edge_text
  local copy = { text = r.text, hls = vim.list_extend({}, r.hls) }
  for k, v in pairs(r) do if copy[k] == nil and k ~= "sig" then copy[k] = v end end
  local hl = color.pick(ramp, dir == "close" and 0.25 or 0.5)
  if hl then copy.hls[#copy.hls + 1] = { 0, #r.text, hl, 140 } end
  return copy
end

function M.clip_rows(S, key, rows, is_thought)
  local f = M.active(S, key)
  if not f or #rows <= 1 then return rows end
  local full_body = #rows - 1
  if f.dir == "open" and f.to_n ~= full_body then
    f.to_n = full_body
    f.cur_n = math.min(full_body, math.floor(f.from_n + (f.to_n - f.from_n) * f.progress + 0.5))
  elseif f.dir == "close" and f.from_n == -1 then
    f.from_n = full_body
    f.cur_n = full_body
  end
  local show_n = clamp(f.cur_n, 0, full_body)
  local out = { rows[1] }
  if show_n == 0 then return out end
  for i = 1, show_n do out[i + 1] = rows[i + 1] end
  if f.phase == "roll" and show_n < full_body then
    out[#out] = soften_edge(S, out[#out], is_thought, f.dir)
  end
  return out
end

function M.clip_range(S, key, rows, marks, key_first, start_idx)
  local f = M.active(S, key)
  if not f then return end
  local full_n = #rows - start_idx + 1
  if f.dir == "open" and f.to_n > 0 and full_n > f.to_n then
    -- New items arrived in this group while opening: show them immediately.
    S.folds[key] = nil
    return
  elseif f.dir == "open" and f.to_n ~= full_n then
    f.to_n = full_n
    f.cur_n = math.min(full_n, math.floor(f.from_n + (f.to_n - f.from_n) * f.progress + 0.5))
  elseif f.dir == "close" and f.from_n == -1 then
    f.from_n = full_n
    f.cur_n = full_n
  end
  local show_n = clamp(f.cur_n, 0, full_n)
  local target_len = start_idx - 1 + show_n
  for ri = #rows, target_len + 1, -1 do
    local rm = marks[ri]
    if rm and key_first[rm.key] == ri then key_first[rm.key] = nil end
    rows[ri] = nil
    marks[ri] = nil
  end
  if show_n > 0 and show_n < full_n then
    local copy = soften_edge(S, rows[#rows], false, f.dir)
    rows[#rows] = copy
    if marks[#rows] then marks[#rows].row = copy end
  end
end

-- Effect contract: tick(S, cfg, now), reset(S) --------------------------------

function M.tick(S, cfg, now)
  if not S.folds or not next(S.folds) then return false, false end
  if not cfg.enabled or not cfg.fold.enabled then
    M.clear(S)
    return true, false
  end
  local needs_redraw, still_active = false, false
  for key, f in pairs(S.folds) do
    local elapsed = now - f.start_ms
    local prev_n = f.cur_n
    local prev_phase = f.phase
    if f.auto and f.wave_ms > 0 and elapsed < f.wave_ms then
      f.phase = "wave"
      f.wave_p = clamp(elapsed / f.wave_ms, 0, 1)
      f.cur_n = f.from_n
      still_active = true
    elseif f.auto and f.hold_ms > 0 and elapsed < (f.wave_ms + f.hold_ms) then
      f.phase = "hold"
      f.wave_p = 1
      f.cur_n = f.from_n
      still_active = true
    else
      f.phase = "roll"
      local roll_elapsed = f.auto and (elapsed - f.wave_ms - (f.hold_ms or 0)) or elapsed
      local t = clamp(roll_elapsed / math.max(1, f.dur_ms), 0, 1)
      local e = f.auto and color.ease.in_out_cubic(t) or color.ease.out_cubic(t)
      f.progress = e
      f.cur_n = math.max(0, math.floor(f.from_n + (f.to_n - f.from_n) * e + 0.5))
      if t >= 1 then
        S.folds[key] = nil
        if S.fading_thought == key then S.fading_thought = nil end
        needs_redraw = true
      else
        still_active = true
        if f.cur_n ~= prev_n or prev_phase ~= f.phase or f.is_thought then
          needs_redraw = true
        end
      end
    end
  end
  return needs_redraw, still_active
end

function M.reset(S)
  M.clear(S)
end

return M

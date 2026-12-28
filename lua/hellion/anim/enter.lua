-- Staggered line-entrance effect for newly landing items (e.g. tool calls),
-- with cross-line chaining so each newly entering tool turns the previous one
-- solid immediately while fading in itself.
-- Implements the anim effect contract: tick(S, cfg, now), reset(S).
local color = require("hellion.anim.color")

local M = {}

local function state(S)
  S.enters = S.enters or { items = {}, order = {}, last_show_at = 0, current_id = nil }
  return S.enters
end

-- Public API ------------------------------------------------------------------

-- Enqueue a newly arrived live item for staggered entrance + fade-in.
function M.enqueue(S, item)
  local cfg = S.anim and S.anim.cfg
  if not (item and item.id and cfg and cfg.enabled and cfg.enter and cfg.enter.enabled) then
    return false
  end
  local st = state(S)
  if st.items[item.id] then return true end

  local now = vim.uv.now()
  local stagger = cfg.dur(cfg.enter.stagger_ms)
  -- First item lands immediately (zero latency); consecutive items in a burst
  -- stagger cleanly by `stagger_ms`, capped so large bursts stay snappy.
  local show_at = now
  if st.last_show_at >= now then
    local max_wait = cfg.dur(cfg.enter.max_wait_ms or 360)
    show_at = math.min(now + max_wait, st.last_show_at + stagger)
  end
  st.last_show_at = show_at
  local shown = show_at <= now
  st.items[item.id] = {
    id = item.id,
    show_at = show_at,
    shown = shown,
  }
  st.order[#st.order + 1] = item.id
  if shown then
    -- Chaining across lines: releasing this item turns any previous entering item solid
    if cfg.enter.chain and st.current_id and st.current_id ~= item.id then
      st.items[st.current_id] = nil
    end
    st.current_id = item.id
  end
  if S.anim_wake then S.anim_wake() end
  return true
end

function M.visible(S, item)
  if not (item and item.id and S.enters) then return true end
  local cfg = S.anim and S.anim.cfg
  if not (cfg and cfg.enabled and cfg.enter and cfg.enter.enabled) then return true end
  local e = S.enters.items[item.id]
  if not e then return true end
  if not e.shown and S.effective and S.effective() == "idle" then
    e.shown = true
    e.show_at = vim.uv.now()
  end
  return e.shown == true
end

function M.active(S, id)
  return S.enters and S.enters.items[id] ~= nil or false
end

-- An item something else animates: it is drawn as it is.
function M.settle(S, id)
  if S.enters then S.enters.items[id] = nil end
end

function M.decorate(S, item, rows)
  if not (item and item.id and S.enters and #rows > 0) then return rows end
  local cfg = S.anim and S.anim.cfg
  if not (cfg and cfg.enabled and cfg.enter and cfg.enter.enabled) then return rows end
  local e = S.enters.items[item.id]
  if not (e and e.shown) then return rows end

  local fade_ms = cfg.dur(cfg.enter.fade_ms)
  local age = vim.uv.now() - e.show_at
  if age >= fade_ms then return rows end
  if not color.R.enter_fade then color.setup() end

  local hl = color.pick(color.R.enter_fade, color.ease.out_cubic(age / fade_ms))
  if not hl then return rows end

  local r = rows[1]
  if not (r and r.text and #r.text > 0) then return rows end
  local copy = { text = r.text, hls = vim.list_extend({}, r.hls) }
  for k, v in pairs(r) do if copy[k] == nil and k ~= "sig" then copy[k] = v end end
  copy.hls[#copy.hls + 1] = { 0, #r.text, hl, 150 }
  local out = { copy }
  for i = 2, #rows do out[i] = rows[i] end
  return out
end

-- Effect contract: tick(S, cfg, now), reset(S) --------------------------------

function M.tick(S, cfg, now)
  local st = S.enters
  if not st or not next(st.items) then return false, false end
  if not (cfg.enabled and cfg.enter and cfg.enter.enabled) then
    M.reset(S)
    return true, false
  end

  local fade_ms = cfg.dur(cfg.enter.fade_ms)
  local needs_redraw, still_active = false, false
  local kept_order = {}

  for _, id in ipairs(st.order) do
    local e = st.items[id]
    if e then
      if not e.shown then
        if now >= e.show_at then
          e.shown = true
          e.show_at = now
          -- Chaining across tool lines: the previous entering tool turns solid immediately
          if cfg.enter.chain and st.current_id and st.current_id ~= id then
            st.items[st.current_id] = nil
          end
          st.current_id = id
          needs_redraw = true
          still_active = true
          kept_order[#kept_order + 1] = id
        else
          still_active = true
          kept_order[#kept_order + 1] = id
        end
      else
        if now - e.show_at >= fade_ms then
          st.items[id] = nil
          if st.current_id == id then st.current_id = nil end
          needs_redraw = true
        else
          needs_redraw = true
          still_active = true
          kept_order[#kept_order + 1] = id
        end
      end
    end
  end

  st.order = kept_order
  return needs_redraw, still_active
end

function M.reset(S)
  if S.enters then
    S.enters = { items = {}, order = {}, last_show_at = 0, current_id = nil }
  end
end

return M

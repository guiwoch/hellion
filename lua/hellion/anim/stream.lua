-- Streaming reveal effect: adaptive incoming text buffer + truecolor fade trail.
-- Implements the anim effect contract: tick(S, cfg, now), reset(S).
local color = require("hellion.anim.color")

local M = {}

local FADE_MARKUP = "[%s%*`_~#]"

local function count_visible(s)
  local n = 0
  for _ in s:gsub(FADE_MARKUP, ""):gmatch("[^\128-\191][\128-\191]*") do n = n + 1 end
  return n
end

local function utf8_advance(text, pos, n_chars)
  local len = #text
  local i = pos
  local count = 0
  while i < len and count < n_chars do
    i = i + 1
    local b = text:byte(i)
    if b >= 0xF0 then i = math.min(len, i + 3)
    elseif b >= 0xE0 then i = math.min(len, i + 2)
    elseif b >= 0xC0 then i = math.min(len, i + 1) end
    count = count + 1
  end
  -- Keep paired markdown delimiters (** / `` / __) together so they do not
  -- flicker as a stray single character for one frame.
  if i > pos and i < len then
    local ch = text:sub(i, i)
    if (ch == "*" or ch == "`" or ch == "_") and text:sub(i + 1, i + 1) == ch then
      i = i + 1
    end
  end
  return i
end

local function word_advance(text, pos, n_words, hold_partial)
  local len = #text
  local i = pos
  local count = 0
  while i < len and count < n_words do
    local s, e = text:find("%S+%s*", i + 1)
    if not s then return len end
    -- While live, hold an incomplete trailing word (no whitespace after it yet)
    -- so partial tokens wait for their rest instead of splitting mid-word.
    if hold_partial and e == len and text:sub(len, len):match("%S") then
      break
    end
    i = e
    count = count + 1
  end
  return i
end

-- Public helpers for drivers & renderer ---------------------------------------

function M.text(it)
  if it.shown ~= nil then return (it.text or ""):sub(1, it.shown) end
  return it.text or ""
end

function M.active(it)
  if not it then return false end
  if it.shown ~= nil and it.shown < #(it.text or "") then return true end
  if it.fades and #it.fades > 0 then return true end
  return false
end

-- Called by the driver when a live chunk arrives. Appends `piece` to `it.text`
-- and either buffers it (when stream animation is enabled) or shows it at once.
function M.push(S, it, piece, streaming)
  local cfg = S.anim and S.anim.cfg
  local use_buf = streaming and cfg and cfg.enabled and cfg.stream.enabled and cfg.stream.mode ~= "instant"
  if use_buf and it.shown == nil then
    it.shown = #(it.text or "")
  end
  it.text = (it.text or "") .. piece
  if use_buf then
    it._last_chunk_ms = vim.uv.now()
    if S.anim_wake then S.anim_wake() end
    return true
  end
  -- Instant mode, but optionally still apply a fade on the new chunk
  if streaming and cfg and cfg.enabled and cfg.stream.trail then
    local vis = count_visible(piece)
    if vis > 0 then
      local entry = { vis = vis, t = vim.uv.now() }
      if cfg.stream.chain then
        it.fades = { entry }
      else
        it.fades = it.fades or {}
        it.fades[#it.fades + 1] = entry
      end
      if S.anim_wake then S.anim_wake() end
    elseif cfg.stream.chain then
      it.fades = nil
    end
  end
  return false
end

function M.decorate(S, it, rows, base)
  local cfg = S.anim and S.anim.cfg
  if not (cfg and cfg.enabled and cfg.stream.trail) then return rows end
  if not it.fades or #it.fades == 0 or #rows == 0 then return rows end
  if not color.R.text_fade then color.setup() end

  local now = vim.uv.now()
  local fade_ms = cfg.dur(cfg.stream.fade_ms)
  local ramp = base == "HellionThought" and color.R.thought_fade
    or base == "HellionNote" and color.R.note_fade
    or color.R.text_fade

  local active = {}
  for _, f in ipairs(it.fades) do
    local age = now - f.t
    if age < fade_ms then
      active[#active + 1] = {
        vis = f.vis,
        hl = color.pick(ramp, color.ease.out_cubic(age / fade_ms)),
      }
    end
  end
  if #active == 0 then return rows end

  local row_i = #rows
  local col_b = #(rows[row_i].text or "")
  local copies = {}

  local function ensure_copy(idx)
    if not copies[idx] then
      local r = rows[idx]
      local copy = { text = r.text, hls = vim.list_extend({}, r.hls) }
      for k, v in pairs(r) do if copy[k] == nil and k ~= "sig" then copy[k] = v end end
      rows[idx] = copy
      copies[idx] = copy
    end
    return copies[idx]
  end

  for fi = #active, 1, -1 do
    local need = active[fi].vis
    local hl = active[fi].hl
    while need > 0 and row_i >= 1 do
      local text = rows[row_i].text or ""
      local span_e = col_b
      local b = col_b
      while b > 0 and need > 0 do
        local c = b
        while c > 1 and text:byte(c) >= 0x80 and text:byte(c) < 0xC0 do c = c - 1 end
        if not text:sub(c, b):match("^%s$") then need = need - 1 end
        b = c - 1
      end
      if span_e > b then
        local copy = ensure_copy(row_i)
        copy.hls[#copy.hls + 1] = { b, span_e, hl, 150 }
      end
      col_b = b
      if col_b <= 0 then
        row_i = row_i - 1
        col_b = row_i >= 1 and #(rows[row_i].text or "") or 0
      end
    end
    if row_i < 1 then break end
  end
  return rows
end

-- Effect contract: tick(S, cfg, now), reset(S) --------------------------------

function M.tick(S, cfg, now)
  local items = S.items or {}
  local start_i = math.max(1, #items - 30)
  local fade_ms = cfg.dur(cfg.stream.fade_ms)
  local needs_redraw, still_active = false, false

  for i = start_i, #items do
    local it = items[i]
    if it and (it.shown ~= nil or (it.fades and #it.fades > 0)) then
      local text = it.text or ""
      local total = #text
      local shown = math.min(it.shown or total, total)
      local pending = total - shown

      if pending > 0 then
        local next_shown
        if not cfg.enabled or not cfg.stream.enabled or cfg.stream.mode == "instant" then
          next_shown = total
        elseif cfg.stream.mode == "word" then
          local words = it.live and math.max(1, math.ceil(pending / 28)) or math.max(3, math.ceil(pending / 12))
          local hold = it.live and it._last_chunk_ms and (now - it._last_chunk_ms < 120)
          next_shown = word_advance(text, shown, words, hold)
        else
          local rate = it.live and cfg.stream.rate or cfg.stream.flush_rate
          local min_step = it.live and 1 or 8
          local step = math.max(min_step, math.ceil(pending * rate * cfg.speed))
          next_shown = utf8_advance(text, shown, step)
        end
        if next_shown > shown then
          if cfg.enabled and cfg.stream.trail then
            local vis = count_visible(text:sub(shown + 1, next_shown))
            if vis > 0 then
              local entry = { vis = vis, t = now }
              if cfg.stream.chain then
                -- Chaining: the newest word becomes the only fading front;
                -- everything before it turns solid immediately.
                it.fades = { entry }
              else
                it.fades = it.fades or {}
                it.fades[#it.fades + 1] = entry
              end
            elseif cfg.stream.chain then
              it.fades = nil
            end
          end
          it.shown = next_shown
          needs_redraw = true
        end
        still_active = true
      end

      if it.fades then
        if not cfg.enabled or not cfg.stream.trail then
          it.fades = nil
          needs_redraw = true
        else
          local kept = {}
          for _, f in ipairs(it.fades) do
            if now - f.t < fade_ms then kept[#kept + 1] = f end
          end
          if #kept > 0 then
            it.fades = kept
            needs_redraw = true
            still_active = true
          else
            it.fades = nil
            if not it.live and (not it.shown or it.shown >= total) then it.shown = nil end
            needs_redraw = true
          end
        end
      elseif not it.live and it.shown ~= nil and it.shown >= total then
        it.shown = nil
        needs_redraw = true
      end
    end
  end

  return needs_redraw, still_active
end

function M.reset(S)
  for _, it in ipairs(S.items or {}) do
    if it.shown ~= nil then it.shown = nil end
    if it.fades ~= nil then it.fades = nil end
  end
end

return M

-- Color interpolation, easing curves, and cached truecolor highlight ramps.
local api = vim.api

local M = {}

function M.clamp(x, lo, hi)
  if x < lo then return lo end
  if x > hi then return hi end
  return x
end

-- Named easing curves (extensible: add any fn(t) -> [0, 1]) ------------------

M.ease = {
  linear = function(t) return M.clamp(t, 0, 1) end,
  out_quad = function(t)
    t = M.clamp(t, 0, 1)
    local u = 1 - t
    return 1 - u * u
  end,
  out_cubic = function(t)
    t = M.clamp(t, 0, 1)
    local u = 1 - t
    return 1 - u * u * u
  end,
  in_out_cubic = function(t)
    t = M.clamp(t, 0, 1)
    if t < 0.5 then return 4 * t * t * t end
    local u = -2 * t + 2
    return 1 - (u * u * u) / 2
  end,
  sine_breath = function(phase)
    return (1 + math.cos(phase * 2 * math.pi)) * 0.5
  end,
}

function M.resolve_ease(e)
  if type(e) == "function" then return e end
  return M.ease[e] or M.ease.out_cubic
end

-- RGB color math --------------------------------------------------------------

local function hex_to_rgb(hex)
  local n = tonumber((hex or ""):gsub("^#", ""), 16) or 0
  return math.floor(n / 65536) % 256, math.floor(n / 256) % 256, n % 256
end

function M.lerp_hex(a, b, t)
  t = M.clamp(t, 0, 1)
  local r1, g1, b1 = hex_to_rgb(a)
  local r2, g2, b2 = hex_to_rgb(b)
  local r = math.floor(r1 + (r2 - r1) * t + 0.5)
  local g = math.floor(g1 + (g2 - g1) * t + 0.5)
  local bl = math.floor(b1 + (b2 - b1) * t + 0.5)
  return ("#%02x%02x%02x"):format(r, g, bl)
end

-- Cached truecolor highlight ramps --------------------------------------------

M.R = {}

function M.make_ramp(prefix, from_hex, to_hex, steps, extra)
  local out = {}
  for i = 1, steps do
    local t = steps == 1 and 1 or ((i - 1) / (steps - 1))
    local name = prefix .. tostring(i)
    local spec = { fg = M.lerp_hex(from_hex, to_hex, t) }
    if extra then
      for k, v in pairs(extra) do spec[k] = v end
    end
    api.nvim_set_hl(0, name, spec)
    out[i] = name
  end
  return out
end

-- Default Gruber Darker animation palette; overridable via setup(palette).
M.DEFAULT_PALETTE = {
  bg_dim       = "#353540",
  bg_thought   = "#322e42",
  bg_note      = "#32323a",
  fg           = "#e4e4ef",
  thought      = "#c2bdd6",
  note         = "#a8a8b4",
  guide        = "#453d41",
  wisteria     = "#9e95c7",
  wisteria_hi  = "#c4baf0",
  wisteria_peak= "#ece6ff",
  wisteria_lo  = "#4e4869",
  green        = "#73c936",
  green_hi     = "#c6ff99",
  red          = "#f43841",
  red_hi       = "#ff969b",
}

function M.setup(overrides)
  local p = vim.tbl_extend("force", M.DEFAULT_PALETTE, overrides or {})
  M.R = {
    text_fade         = M.make_ramp("HellionTextFade",        p.bg_dim,     p.fg,          8),
    thought_fade      = M.make_ramp("HellionThoughtFade",     p.bg_thought, p.thought,     8, { italic = true }),
    note_fade         = M.make_ramp("HellionNoteFade",        p.bg_note,    p.note,        8),
    thought_breath    = M.make_ramp("HellionThoughtBreath",   p.wisteria_lo,p.wisteria_hi, 12, { bold = true }),
    tool_pulse        = M.make_ramp("HellionToolPulse",       p.wisteria_lo,p.wisteria_hi, 12, { bold = true }),
    tool_done_flash   = M.make_ramp("HellionToolDoneFlash",   p.green_hi,   p.green,       8, { bold = true }),
    tool_err_flash    = M.make_ramp("HellionToolErrFlash",    p.red_hi,     p.red,         8, { bold = true }),
    spine_glow        = M.make_ramp("HellionSpineGlow",       p.guide,      p.wisteria_peak, 10, { bold = true }),
    thought_wash      = M.make_ramp("HellionThoughtWash",     p.thought,    "#5c5770",       6,  { italic = true }),
    head_fade         = M.make_ramp("HellionHeadFade",        p.bg_thought, p.wisteria,      10, { bold = true }),
    preview_fade      = M.make_ramp("HellionPreviewFade",     p.bg_note,    p.note,        8),
    fold_edge_thought = M.make_ramp("HellionFoldEdgeT",       p.bg_thought, p.thought,     6, { italic = true }),
    fold_edge_text    = M.make_ramp("HellionFoldEdgeN",       p.bg_note,    "#9a9a9a",     6),
    status_fade       = M.make_ramp("HellionStatusFade",      p.bg_thought, p.wisteria,    8, { bold = true }),
    status_done_flash = M.make_ramp("HellionStatusDoneFlash", p.green_hi,   p.wisteria,    8, { bold = true }),
    enter_fade        = M.make_ramp("HellionEnterFade",       p.bg_dim,     p.fg,          8),
    reply_dim         = M.make_ramp("HellionReplyDim",        "#8c8c96",    "#f5f5f5",     8),
    reply_rail        = M.make_ramp("HellionReplyRail",       p.wisteria,   "#ffdd33",     8, { bold = true }),
  }
  return M.R
end

function M.pick(ramp, t)
  if not ramp or #ramp == 0 then return nil end
  t = M.clamp(t, 0, 1)
  local idx = math.floor(t * (#ramp - 1) + 0.5) + 1
  return ramp[M.clamp(idx, 1, #ramp)]
end

return M

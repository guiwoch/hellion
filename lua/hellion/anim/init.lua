-- Animation engine facade: presets & user config, extensible effect registry,
-- and a single on-demand frame scheduler.
--
-- Adding a new animation effect:
--   S.anim.register("my_effect", {
--     tick  = function(S, cfg, now) return needs_redraw, still_active end, -- optional
--     draw  = function(S, cfg, now) return still_active end,               -- optional
--     reset = function(S) end,                                             -- optional
--   })
--
-- Customizing live:
--   S.anim.set_preset("expressive") -- "snappy" | "expressive" | "minimal" | "off"
--   S.anim.configure({ speed = 1.25, stream = { mode = "word" }, fold = { scopes = { work = false } } })
local api = vim.api
local color = require("hellion.anim.color")
local stream = require("hellion.anim.stream")
local fold = require("hellion.anim.fold")
local enter = require("hellion.anim.enter")
local overlay = require("hellion.anim.overlay")
local work = require("hellion.anim.work")
local swap = require("hellion.anim.swap")

local M = {
  color = color,
  stream = stream,
  fold = fold,
  enter = enter,
  overlay = overlay,
  work = work,
  swap = swap,
}

M.PRESET_ORDER = { "snappy", "expressive", "minimal", "off" }

M.presets = {
  snappy = {
    enabled = true,
    fps = 30,
    speed = 1.0,
    glow = 1.0,
  },
  expressive = {
    enabled = true,
    fps = 30,
    speed = 0.85,
    glow = 1.2,
    stream = { fade_ms = 260 },
    fold = {
      manual_ms = 240,
      auto_row_ms = 65,
      auto_wave_min_ms = 340,
      auto_wave_max_ms = 540,
      auto_hold_ms = 80,
      auto_roll_ms = 290,
      auto_zip_ms = 460,
    },
    flash = { tool_done_ms = 320 },
    enter = { stagger_ms = 90, fade_ms = 220 },
  },
  minimal = {
    enabled = true,
    fps = 30,
    speed = 1.35,
    glow = 0.7,
    stream = { trail = false },
    fold = { enabled = false },
    enter = { enabled = false },
    flash = { enabled = false },
    status = { fade = false },
    reply = { fade_ms = 0 },
  },
  off = {
    enabled = false,
  },
}

M.defaults = {
  enabled = true,
  preset = "snappy",
  fps = 30,
  speed = 1.0,
  glow = 1.0,
  palette = nil,
  stream = {
    enabled = true,
    mode = "word",       -- "word" | "char" | "instant"
    chain = true,        -- true: new word turns previous solid immediately; false: multi-word trail
    rate = 0.22,         -- proportional drain factor while live (char mode)
    flush_rate = 0.50,   -- proportional flush factor once settled (char mode)
    trail = true,        -- truecolor fade-in on newly revealed words
    fade_ms = 160,
  },
  fold = {
    enabled = true,
    thought_style = "wave_roll", -- "wave_roll" (climb then collapse) | "zipper" (climb while collapsing)
    manual_ms = 210,
    auto_row_ms = 55,
    auto_wave_min_ms = 280,
    auto_wave_max_ms = 460,
    auto_hold_ms = 60,
    auto_roll_ms = 240,
    auto_zip_ms = 380,
    edge_fade = true,
    scopes = { thought = true, tool = true, work = true, quote = true },
  },
  indicators = {
    enabled = true,
    thought_period_ms = 1600,
    tool_period_ms = 1200,
    spinner_ms = 80,
  },
  flash = {
    enabled = true,
    tool_done_ms = 260,
  },
  enter = {
    enabled = true,
    stagger_ms = 75,     -- delay between consecutive tools arriving in a burst
    max_wait_ms = 360,   -- cap total stagger queue depth so big bursts stay snappy
    fade_ms = 180,       -- fade-in duration for each landing tool row
    chain = true,        -- newly landing tool turns previous entering tool solid
  },
  work = {
    in_ms = 320,         -- a tool joining the folded block's step fades in
  },
  swap = {
    ms = 640,            -- a whole swap: the old darkens until gone, then the new brightens
  },
  status = {
    fade = true,
    fade_ms = 180,
  },
  reply = {
    fade_ms = 180,
  },
}

function M.setup_highlights(palette)
  return color.setup(palette)
end

function M.build_config(opts)
  opts = opts or {}
  local preset_name = opts.preset or M.defaults.preset
  local preset = M.presets[preset_name] or M.presets.snappy
  local cfg = vim.tbl_deep_extend("force", {}, M.defaults, preset, opts)
  cfg.preset = M.presets[preset_name] and preset_name or "custom"
  cfg.fps = color.clamp(tonumber(cfg.fps) or 30, 10, 60)
  cfg.speed = math.max(0.25, tonumber(cfg.speed) or 1.0)
  function cfg.frame_ms() return math.max(16, math.floor(1000 / cfg.fps + 0.5)) end
  function cfg.dur(ms) return math.max(16, math.floor((ms or 0) / cfg.speed + 0.5)) end
  return cfg
end

function M.attach(S, opts)
  if S.thought_bottom == nil then S.thought_bottom = true end
  if S.thought_live == nil then S.thought_live = false end
  S.folds = S.folds or {}

  local buf = S.buf
  local timer = nil
  local effects = {}
  local effect_order = {}

  local cfg = M.build_config(opts or S.anim_opts)
  color.setup(cfg.palette)

  local function stop_timer()
    if timer then
      timer:stop()
      timer:close()
      timer = nil
    end
  end

  local function run_draws(now)
    local active = false
    for _, name in ipairs(effect_order) do
      local eff = effects[name]
      if eff and eff.draw and eff.draw(S, cfg, now) then
        active = true
      end
    end
    -- Stay alive if any registered stream, fold, or entrance still needs ticking
    if S.folds and next(S.folds) then active = true end
    if S.enters and next(S.enters.items) then active = true end
    for i = #(S.items or {}), math.max(1, #(S.items or {}) - 30), -1 do
      if stream.active(S.items[i]) then active = true; break end
    end
    return active
  end

  local function tick()
    if not api.nvim_buf_is_valid(buf) then return stop_timer() end
    local now = vim.uv.now()
    local needs_redraw, still_active = false, false
    for _, name in ipairs(effect_order) do
      local eff = effects[name]
      if eff and eff.tick then
        local r, a = eff.tick(S, cfg, now)
        if r then needs_redraw = true end
        if a then still_active = true end
      end
    end
    if needs_redraw then S.redraw() end
    if run_draws(now) then still_active = true end
    if not still_active then stop_timer() end
  end

  local function start_timer()
    if timer or not api.nvim_buf_is_valid(buf) then return end
    local ms = cfg.frame_ms()
    timer = vim.uv.new_timer()
    timer:start(ms, ms, vim.schedule_wrap(tick))
  end

  local controller = {
    cfg = cfg,
    effects = effects,
  }

  function controller.register(name, eff)
    if not effects[name] then effect_order[#effect_order + 1] = name end
    effects[name] = eff
  end

  function controller.unregister(name)
    if effects[name] and effects[name].reset then effects[name].reset(S) end
    effects[name] = nil
    for i, n in ipairs(effect_order) do
      if n == name then table.remove(effect_order, i); break end
    end
  end

  function controller.reset()
    stop_timer()
    for _, name in ipairs(effect_order) do
      local eff = effects[name]
      if eff and eff.reset then eff.reset(S) end
    end
  end

  function controller.configure(patch)
    local prev_fps = cfg.fps
    local base = patch and patch.preset and { preset = patch.preset } or {}
    local merged = patch and patch.preset
      and vim.tbl_deep_extend("force", base, patch)
      or vim.tbl_deep_extend("force", S.anim_opts or {}, patch or {})
    S.anim_opts = merged
    cfg = M.build_config(merged)
    controller.cfg = cfg
    if cfg.palette then color.setup(cfg.palette) end
    if not cfg.enabled then
      controller.reset()
    elseif timer and cfg.fps ~= prev_fps then
      stop_timer()
      start_timer()
    end
    if S.redraw and api.nvim_buf_is_valid(buf) then S.redraw({ stay = true }) end
    return cfg
  end

  function controller.set_preset(name)
    if not M.presets[name] then return nil end
    return controller.configure({ preset = name })
  end

  function controller.cycle_preset()
    local cur = cfg.preset
    local next_idx = 1
    for i, name in ipairs(M.PRESET_ORDER) do
      if name == cur then next_idx = (i % #M.PRESET_ORDER) + 1; break end
    end
    return controller.set_preset(M.PRESET_ORDER[next_idx])
  end

  local STREAM_MODES = { "word", "char", "instant" }
  function controller.cycle_stream_mode()
    local cur = cfg.stream.mode
    local next_idx = 1
    for i, mode in ipairs(STREAM_MODES) do
      if mode == cur then next_idx = (i % #STREAM_MODES) + 1; break end
    end
    return controller.configure({ stream = { mode = STREAM_MODES[next_idx] } })
  end

  local THOUGHT_STYLES = { "wave_roll", "zipper" }
  function controller.cycle_thought_style()
    local cur = cfg.fold.thought_style
    local next_idx = 1
    for i, style in ipairs(THOUGHT_STYLES) do
      if style == cur then next_idx = (i % #THOUGHT_STYLES) + 1; break end
    end
    return controller.configure({ fold = { thought_style = THOUGHT_STYLES[next_idx] } })
  end

  S.anim = controller

  -- Built-in effects (registered in execution order)
  controller.register("stream", stream)
  controller.register("enter", enter)
  controller.register("fold", fold)
  controller.register("work", work)
  controller.register("swap", swap)
  controller.register("overlay", overlay.create(S))

  function S.spin_draw()
    local now = vim.uv.now()
    if run_draws(now) then start_timer() end
  end

  function S.anim_wake()
    if cfg.enabled then start_timer() end
  end

  return controller
end

return M

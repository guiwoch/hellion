-- Extmark overlay effects: live thought breath, running tool pulse, tool
-- completion flash, thought consolidation spine glow, and status row transitions.
-- Implements the anim effect contract: draw(S, cfg, now), reset(S).
local api = vim.api
local color = require("hellion.anim.color")
local fold = require("hellion.anim.fold")

local M = {}

function M.create(S)
  local buf = S.buf
  local ns = api.nvim_create_namespace("hellion_spin")
  local spin_id, work_id, fade_id = nil, nil, nil
  local tinted_lines = {}
  local wash_ids = {}
  local prev_live_thought = nil
  local prev_running_tools = {}
  local tool_flashes = {}
  local tool_flash_ids = {}
  local prev_row_state = nil
  local row_transition = nil

  local function tint_spine(l, hl, glyph)
    local pid = S.pre_ids and S.pre_ids[l]
    local r = S.last_rows and S.last_rows[l]
    if not (pid and r and r.pre) then return end
    local virt, changed = {}, false
    for _, chunk in ipairs(r.pre) do
      if chunk[1]:find("│", 1, true) then
        local txt = glyph and (chunk[1]:gsub("│", glyph, 1)) or chunk[1]
        virt[#virt + 1] = { txt, hl or chunk[2] }
        changed = true
      else
        virt[#virt + 1] = chunk
      end
    end
    if changed then
      pcall(api.nvim_buf_set_extmark, buf, S.ns, l - 1, 0,
        { id = pid, virt_text = virt, virt_text_pos = "inline", right_gravity = false })
      tinted_lines[l] = (hl or glyph) and true or nil
    end
  end

  local function clear_spine_tint()
    for l in pairs(tinted_lines) do tint_spine(l, nil, nil) end
    tinted_lines = {}
  end

  local function set_wash(l, hl)
    if not hl then
      if wash_ids[l] then
        pcall(api.nvim_buf_del_extmark, buf, ns, wash_ids[l])
        wash_ids[l] = nil
      end
      return
    end
    local line = api.nvim_buf_get_lines(buf, l - 1, l, false)[1] or ""
    if #line == 0 then return end
    wash_ids[l] = api.nvim_buf_set_extmark(buf, ns, l - 1, 0, {
      id = wash_ids[l],
      end_col = #line,
      hl_group = hl,
      priority = 135,
    })
  end

  local function clear_wash()
    for l, eid in pairs(wash_ids) do
      pcall(api.nvim_buf_del_extmark, buf, ns, eid)
      wash_ids[l] = nil
    end
  end

  local function thought_glyph_at(cfg, now)
    if not (cfg.enabled and cfg.indicators.enabled) then
      return { "∴", "HellionToolName" }
    end
    local period = cfg.dur(cfg.indicators.thought_period_ms)
    local phase = (now % period) / period
    local level = color.ease.sine_breath(phase)
    local glyph = (phase >= 0.25 and phase < 0.75) and "∵" or "∴"
    return { glyph, color.pick(color.R.thought_breath, level) }
  end

  local function tool_dot_at(cfg, now)
    if not (cfg.enabled and cfg.indicators.enabled) then
      return { "⏺", "HellionToolName" }
    end
    local period = cfg.dur(cfg.indicators.tool_period_ms)
    local phase = (now % period) / period
    local level = color.ease.sine_breath(phase)
    return { "⏺", color.pick(color.R.tool_pulse, level) }
  end

  local function find_recent_item(id)
    for i = #S.items, math.max(1, #S.items - 20), -1 do
      if S.items[i] and S.items[i].id == id then return S.items[i] end
    end
  end

  local function body_span(key, last)
    local fl = S.key_first[key]
    if not fl or fl > last then return nil, 0 end
    local bot = fl
    while bot < last and S.marks[bot + 1] and S.marks[bot + 1].key == key do bot = bot + 1 end
    return fl, math.max(0, bot - fl), bot
  end

  local effect = {}

  function effect.draw(_, cfg, now)
    if not api.nvim_buf_is_valid(buf) then return false end
    local last = api.nvim_buf_line_count(buf)
    local animated = false

    -- 1. Live thought consolidation transitions (only when live thoughts expand)
    if not S.thought_live then
      prev_live_thought = nil
      if S.fading_thought then
        S.fading_thought = nil
        clear_spine_tint()
      end
    elseif S.thought_bottom and S.tail_live == "thought" and S.tail_live_id then
      prev_live_thought = S.tail_live_id
      if S.fading_thought and S.fading_thought ~= S.tail_live_id then
        clear_spine_tint()
        fold.cancel(S, S.fading_thought)
      end
    elseif S.thought_bottom and prev_live_thought then
      local tid = prev_live_thought
      local th = find_recent_item(tid)
      -- Wait only for unrevealed buffered characters (not the fade-out tail)
      -- so the upward spine wave starts right as the thought finishes.
      if th and th.shown ~= nil and th.shown < #(th.text or "") then
        S.fading_thought = tid
        animated = true
      else
        prev_live_thought = nil
        if S.open_tools[tid] == nil then
          local fl, n_body, bot = body_span(tid, last)
          if cfg.enabled and cfg.fold.enabled and cfg.fold.scopes.thought ~= false then
            S.fading_thought = tid
            local style = cfg.fold.thought_style or "wave_roll"
            if style == "zipper" then
              local zip_ms = (cfg.fold.auto_zip_ms or 380) + math.min(120, n_body * 8)
              fold.start(S, tid, "close", n_body, 0, {
                is_thought = true,
                scope = "thought",
                auto = true,
                wave_ms = 0,
                hold_ms = 0,
                dur_ms = zip_ms,
              })
            else
              -- Freeze visible travel span once at start so scrolling below
              -- never bounces the climbing ∴ mid-flight.
              local top_vis, bot_vis = (fl or 0) + 1, bot or (fl or 0)
              if fl and n_body > 0 and S.win and api.nvim_win_is_valid(S.win) then
                local w0 = api.nvim_win_call(S.win, function() return vim.fn.line("w0") end)
                local w1 = api.nvim_win_call(S.win, function() return vim.fn.line("w$") end)
                if w0 > top_vis and w0 <= bot_vis then top_vis = w0 end
                if w1 < bot_vis and w1 >= top_vis then bot_vis = w1 end
              end
              local vis_rows = n_body > 0 and math.max(1, bot_vis - top_vis + 1) or 0
              local wave_ms = n_body > 0
                and color.clamp(vis_rows * (cfg.fold.auto_row_ms or 55),
                  cfg.fold.auto_wave_min_ms or 280, cfg.fold.auto_wave_max_ms or 460)
                or 80
              local roll_ms = (cfg.fold.auto_roll_ms or 240) + math.min(60, vis_rows * 4)
              fold.start(S, tid, "close", n_body, 0, {
                is_thought = true,
                scope = "thought",
                auto = true,
                wave_ms = wave_ms,
                hold_ms = n_body > 0 and (cfg.fold.auto_hold_ms or 60) or 0,
                dur_ms = roll_ms,
                wave_top = top_vis,
                wave_bot = bot_vis,
              })
            end
            animated = true
          else
            S.fading_thought = nil
            vim.schedule(function() S.redraw() end)
          end
        end
      end
    elseif not S.thought_bottom then
      if prev_live_thought then
        local tid = prev_live_thought
        prev_live_thought = nil
        local th = find_recent_item(tid)
        if th and not th.live and S.open_tools[tid] == nil then
          local _, n_body = body_span(tid, last)
          if n_body > 0 and cfg.enabled and cfg.fold.enabled and cfg.fold.scopes.thought ~= false then
            S.fading_thought = tid
            fold.start(S, tid, "close", n_body, 0, {
              is_thought = true,
              scope = "thought",
              auto = false,
              dur_ms = cfg.fold.manual_ms,
            })
            animated = true
          else
            S.fading_thought = nil
          end
        end
      end
      if not S.fading_thought then clear_spine_tint() end
    end

    -- 2. Tool completion flashes
    local cur_running = {}
    for l = #S.marks, math.max(1, #S.marks - 400), -1 do
      local m = S.marks[l]
      if m and m.off == 0 and m.kind == "tool" and m.item then
        if not m.item.output then
          cur_running[m.item.id] = true
        elseif prev_running_tools[m.item.id] and cfg.enabled and cfg.flash.enabled then
          tool_flashes[m.item.id] = { start_ms = now, err = m.item.output.error == true }
        end
      end
    end
    prev_running_tools = cur_running

    local flash_ms = cfg.dur(cfg.flash.tool_done_ms)
    for id, fl in pairs(tool_flashes) do
      local age = now - fl.start_ms
      local line = S.key_first[id]
      if not (cfg.enabled and cfg.flash.enabled) or age >= flash_ms or not line or line > last then
        if tool_flash_ids[id] then
          pcall(api.nvim_buf_del_extmark, buf, ns, tool_flash_ids[id])
          tool_flash_ids[id] = nil
        end
        tool_flashes[id] = nil
      else
        local t = color.ease.out_cubic(age / flash_ms)
        local ramp = fl.err and color.R.tool_err_flash or color.R.tool_done_flash
        tool_flash_ids[id] = api.nvim_buf_set_extmark(buf, ns, line - 1, 0, {
          id = tool_flash_ids[id],
          virt_text = { { "⏺", color.pick(ramp, t) } },
          virt_text_pos = "overlay",
        })
        animated = true
      end
    end

    -- 3. Upward spine glow + top header fade-in during thought consolidation
    local fade_key = S.fading_thought
    local af = fade_key and fold.active(S, fade_key)
    local fade_line, n_body, bot = nil, 0, nil
    if fade_key then fade_line, n_body, bot = body_span(fade_key, last) end
    if af and af.auto and fade_line then
      local is_zipper = (af.wave_ms or 0) == 0
      if is_zipper then
        clear_wash()
        if n_body > 0 then
          local lead_hl = color.pick(color.R.spine_glow, 0.45)
          for l = fade_line + 1, bot do
            if l == bot then
              tint_spine(l, color.pick(color.R.spine_glow, 1.0), "∴")
            elseif l == bot - 1 then
              tint_spine(l, lead_hl, nil)
            else
              tint_spine(l, nil, nil)
            end
          end
          animated = true
        else
          clear_spine_tint()
        end
        if af.progress < 0.65 then
          local head = api.nvim_buf_get_lines(buf, fade_line - 1, fade_line, false)[1] or ""
          if head:find("∵ Thought", 1, true) or head:find("∴ Thought", 1, true) then
            local hp = color.clamp(af.progress / 0.65, 0, 1)
            local hl = color.pick(color.R.head_fade, color.ease.out_cubic(hp))
            fade_id = api.nvim_buf_set_extmark(buf, ns, fade_line - 1, 0,
              { id = fade_id, virt_text = { { head, hl } }, virt_text_pos = "overlay" })
            animated = true
          end
        elseif fade_id then
          api.nvim_buf_del_extmark(buf, ns, fade_id); fade_id = nil
        end
      else
        -- Two-phase wave_roll: brisk monotonic ∴ climb + quiet dim wash, brief
        -- top hold, then snappy roll-up with no second glow.
        if n_body > 0 then
          local dim_hl = color.pick(color.R.thought_wash, 1.0)
          if af.phase == "wave" then
            local top_vis = color.clamp(af.wave_top or (fade_line + 1), fade_line + 1, bot)
            local bot_vis = color.clamp(af.wave_bot or bot, top_vis, bot)
            local center = bot_vis - af.wave_p * (bot_vis - top_vis)
            local head_row = math.floor(center + 0.5)
            local tail_hl = color.pick(color.R.spine_glow, 0.45)
            for l = fade_line + 1, bot do
              if l == head_row then
                tint_spine(l, color.pick(color.R.spine_glow, 1.0), "∴")
                set_wash(l, nil)
              elseif l == head_row + 1 then
                tint_spine(l, tail_hl, nil)
                set_wash(l, dim_hl)
              elseif l > head_row + 1 then
                tint_spine(l, nil, nil)
                set_wash(l, dim_hl)
              else
                tint_spine(l, nil, nil)
                set_wash(l, nil)
              end
            end
          else
            clear_spine_tint()
            for l = fade_line + 1, bot do set_wash(l, dim_hl) end
            for l in pairs(wash_ids) do
              if l > bot or l <= fade_line then set_wash(l, nil) end
            end
          end
          animated = true
        else
          clear_spine_tint()
          clear_wash()
        end
        if af.phase == "wave" then
          local head = api.nvim_buf_get_lines(buf, fade_line - 1, fade_line, false)[1] or ""
          if head:find("∵ Thought", 1, true) or head:find("∴ Thought", 1, true) then
            local hp = color.clamp((af.wave_p - 0.6) / 0.4, 0, 1)
            local hl = color.pick(color.R.head_fade, color.ease.out_cubic(hp))
            fade_id = api.nvim_buf_set_extmark(buf, ns, fade_line - 1, 0,
              { id = fade_id, virt_text = { { head, hl } }, virt_text_pos = "overlay" })
            animated = true
          end
        elseif fade_id then
          api.nvim_buf_del_extmark(buf, ns, fade_id); fade_id = nil
        end
      end
    else
      clear_spine_tint()
      clear_wash()
      if fade_id then api.nvim_buf_del_extmark(buf, ns, fade_id); fade_id = nil end
    end

    -- 4. Bottom status row + state-transition bloom
    local wm = S.marks[last]
    if wm and wm.kind == "working" then
      local rstate = S.row_state and S.row_state() or nil
      if rstate ~= prev_row_state then
        if prev_row_state ~= nil and rstate ~= nil and cfg.enabled and cfg.status.fade then
          row_transition = { start_ms = now, state = rstate }
        end
        prev_row_state = rstate
      end

      local chunks, row_anim
      if af and af.auto and (((af.wave_ms or 0) > 0 and af.phase == "wave" and af.wave_p < 0.35)
          or ((af.wave_ms or 0) == 0 and af.progress < 0.25)) then
        local fp = (af.wave_ms or 0) > 0 and (af.wave_p / 0.35) or (af.progress / 0.25)
        local hl = color.pick(color.R.status_fade, 1 - color.ease.out_cubic(fp))
        chunks, row_anim = { { "∴ Thinking", hl } }, true
      else
        local spin_ms = math.max(30, cfg.dur(cfg.indicators.spinner_ms))
        local spin_idx = (cfg.enabled and cfg.indicators.enabled)
          and ((math.floor(now / spin_ms) % #S.spinner) + 1)
          or 1
        local tg = thought_glyph_at(cfg, now)
        chunks, row_anim = S.row_chunks(S.spinner[spin_idx], tg)
        if not (cfg.enabled and cfg.indicators.enabled) then row_anim = false end
        if af then row_anim = true end
        if row_transition and chunks and chunks[1] then
          local sfade_ms = cfg.dur(cfg.status.fade_ms)
          local age = now - row_transition.start_ms
          if age < sfade_ms then
            local t = color.ease.out_cubic(age / sfade_ms)
            local ramp = row_transition.state == "done" and color.R.status_done_flash or color.R.status_fade
            chunks[1] = { chunks[1][1], color.pick(ramp, t) }
            row_anim = true
          else
            row_transition = nil
          end
        end
      end
      if row_anim then animated = true end
      if chunks then
        work_id = api.nvim_buf_set_extmark(buf, ns, last - 1, 0,
          { id = work_id, virt_text = chunks, virt_text_pos = "eol", hl_mode = "combine" })
      elseif work_id then
        api.nvim_buf_del_extmark(buf, ns, work_id); work_id = nil
      end
    elseif work_id then
      api.nvim_buf_del_extmark(buf, ns, work_id); work_id = nil
    end

    -- 5. Running tool / top-mode live thought pulse
    local at
    if S.effective() == "working" and not S.view then
      for l = #S.marks, math.max(1, #S.marks - 400), -1 do
        local m = S.marks[l]
        if m and m.off == 0 and m.kind == "tool" and m.item and not m.item.output then
          at = l; break
        end
        if not S.thought_bottom and m and m.off == 0 and m.kind == "thought" and m.item and m.item.live then
          at = l; break
        end
        if m and m.off == 0 and m.kind == "work" and m.row and m.row.text:find("running ", 1, true) then
          at = l; break
        end
      end
    end
    if not at then
      if spin_id then api.nvim_buf_del_extmark(buf, ns, spin_id); spin_id = nil end
    elseif at <= last then
      local dot = tool_dot_at(cfg, now)
      local col, sopts = 0, nil
      if S.marks[at].kind == "tool" then
        sopts = { id = spin_id, virt_text = { dot }, virt_text_pos = "overlay" }
      elseif S.marks[at].kind == "thought" then
        col = 0
        sopts = { id = spin_id, virt_text = { thought_glyph_at(cfg, now) }, virt_text_pos = "overlay" }
      else
        sopts = { id = spin_id, virt_text = { { " " .. dot[1], dot[2] } }, virt_text_pos = "eol",
          hl_mode = "combine" }
      end
      spin_id = api.nvim_buf_set_extmark(buf, ns, at - 1, col, sopts)
      if cfg.enabled and cfg.indicators.enabled then animated = true end
    end

    return animated
  end

  function effect.reset()
    clear_spine_tint()
    clear_wash()
    if fade_id then pcall(api.nvim_buf_del_extmark, buf, ns, fade_id); fade_id = nil end
    for id, eid in pairs(tool_flash_ids) do
      pcall(api.nvim_buf_del_extmark, buf, ns, eid)
      tool_flash_ids[id] = nil
    end
    tool_flashes = {}
    row_transition = nil
  end

  return effect
end

return M

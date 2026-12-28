-- Modular animation engine: presets, live customization, extensible effect
-- registry, buffered streaming reveal, animated fold/unfold, thought roll-up,
-- and tool completion flash.
local root = vim.env.HELLION_ROOT
local T = dofile(root .. "/tests/lib.lua")
local S = T.start_hellion(root)
local anim = require("hellion.anim")
local api = vim.api

local tw, tb = T.win("Hellion transcript")
local cw, cb = T.win("Hellion compose")
T.assert(tw and tb and cw and cb, "windows not ready")
T.wait(5000, function() return S.acp and S.acp.session_id ~= nil end, "acp session_id")

-- 1. Truecolor highlight ramps are initialized via anim.color
T.assert(anim.color.R.text_fade and #anim.color.R.text_fade == 8, "text_fade ramp missing")
T.assert(anim.color.R.thought_breath and #anim.color.R.thought_breath == 12, "thought_breath ramp missing")
T.assert(anim.color.R.spine_glow and #anim.color.R.spine_glow == 10, "spine_glow ramp missing")
T.assert(anim.color.R.tool_done_flash and #anim.color.R.tool_done_flash == 8, "tool_done_flash ramp missing")
T.assert(S.anim and S.anim.cfg.preset == "snappy", "default preset should be snappy")
T.pass("anim: modular truecolor ramps and default snappy preset initialized")

-- 2. Thought consolidation runs animated roll-up (wave -> roll -> folded) when live thoughts expand
S.thought_live = true
api.nvim_buf_set_lines(cb, 0, -1, false, { "thinkonly" })
S.send()
T.wait(2000, function() return S.tail_live == "thought" and T.find_line(tb, "Second line of thought.") ~= nil end, "live thought")
local tid = S.tail_live_id
T.assert(tid ~= nil, "tail_live_id should be set")
local saw_auto_fold, saw_spine_glyph, saw_spine_glow = false, false, false
T.wait(3000, function()
  local f = anim.fold.active(S, tid)
  if f and f.auto then
    saw_auto_fold = true
    local fl = S.key_first[tid]
    if fl then
      for l = fl + 1, fl + 4 do
        local pid = S.pre_ids and S.pre_ids[l]
        if pid then
          local ext = api.nvim_buf_get_extmark_by_id(tb, S.ns, pid, { details = true })
          local vt = ext and ext[3] and ext[3].virt_text
          if vt and vt[1] then
            if vt[1][1]:find("∴", 1, true) or vt[1][1]:find("∵", 1, true) then saw_spine_glyph = true end
            if vt[1][2] and vt[1][2]:match("^HellionSpineGlow%d+$") then saw_spine_glow = true end
          end
        end
      end
    end
  end
  return S.fading_thought == nil and not anim.fold.active(S, tid) and T.find_line(tb, "∴ Thought") ~= nil
end, "thought auto roll-up collapse")
T.assert(saw_auto_fold, "thought should animate through anim.fold auto roll-up")
T.assert(saw_spine_glyph and saw_spine_glow, "thought wave_roll should carry ∴ with HellionSpineGlow up the spine")
T.pass("anim: thought consolidation carries ∴ up the spine then rolls up")

-- 3. Manual <CR> unfold and fold animate via anim.fold and are interruptible
api.nvim_set_current_win(tw)
local folded_l = T.find_line(tb, "∴ Thought")
T.assert(folded_l ~= nil, "folded thought line missing")
api.nvim_win_set_cursor(tw, { folded_l, 0 })
T.keys("<CR>")
T.assert(anim.fold.active(S, tid) and anim.fold.active(S, tid).dir == "open", "manual unfold should start open fold")
-- Interrupt mid-animation by pressing <CR> again immediately: reverses cleanly to close
T.keys("<CR>")
T.assert(anim.fold.active(S, tid) and anim.fold.active(S, tid).dir == "close", "pressing <CR> mid-unfold should reverse to close")
T.wait(1000, function() return not anim.fold.active(S, tid) and T.find_line(tb, "Second line of thought.") == nil end, "reversed close finishes")
-- Open again and let it finish cleanly
T.keys("<CR>")
T.wait(1000, function() return not anim.fold.active(S, tid) and T.find_line(tb, "Second line of thought.") ~= nil end, "manual unfold finishes")
T.pass("anim: manual fold/unfold animates smoothly and reverses cleanly mid-flight")

-- 4. Tool completion triggers a brief truecolor completion flash on ⏺
local ns_spin = api.nvim_create_namespace("hellion_spin")
local live_tool = { kind = "tool", id = "flash-t1", ts = "16:00", name = "Bash", hint = "echo hi" }
-- (in a turn of its own, or it would fold the thought above into its work)
S.items[#S.items + 1] = { kind = "user", id = "flash-u", ts = "16:00", text = "flash" }
S.items[#S.items + 1] = live_tool
S.hook = { state = "working", since = os.time(), activity = "Bash", updated = os.time() }
S.redraw()
live_tool.output = { lang = "", body = "hi", error = false }
S.hook = { state = "idle", last_turn = 1, updated = os.time() }
S.redraw()
local tline = S.key_first["flash-t1"]
T.assert(tline ~= nil, "tool line missing")
local saw_flash = false
for _, m in ipairs(api.nvim_buf_get_extmarks(tb, ns_spin, { tline - 1, 0 }, { tline - 1, -1 }, { details = true })) do
  for _, c in ipairs(m[4].virt_text or {}) do
    if c[2] and c[2]:match("^HellionToolDoneFlash%d+$") then saw_flash = true end
  end
end
T.assert(saw_flash, "completed tool should show HellionToolDoneFlash extmark")
T.wait(1000, function()
  local marks = api.nvim_buf_get_extmarks(tb, ns_spin, { tline - 1, 0 }, { tline - 1, -1 }, { details = true })
  return #marks == 0
end, "tool flash clears cleanly")
T.pass("anim: tool completion plays truecolor flash and clears cleanly")

-- 5. Presets, live configure(), and custom effect registration
S.anim.set_preset("off")
T.assert(S.anim.cfg.enabled == false and S.anim.cfg.preset == "off", "off preset should disable animations")
-- With animations off, <CR> on the thought folds instantaneously with no active fold
local open_l = T.find_line(tb, "∵ Thought")
api.nvim_win_set_cursor(tw, { open_l, 0 })
T.keys("<CR>")
T.assert(not anim.fold.active(S, tid) and T.find_line(tb, "Second line of thought.") == nil,
  "off preset should fold instantaneously")

S.anim.cycle_preset()
T.assert(S.anim.cfg.preset == "snappy" and S.anim.cfg.enabled == true, "cycle_preset should wrap back to snappy")
S.anim.configure({ speed = 2.0, stream = { mode = "word" } })
T.assert(S.anim.cfg.speed == 2.0 and S.anim.cfg.stream.mode == "word", "configure() should merge custom overrides")

-- Register a custom effect on the scheduler and verify it ticks and unregisters cleanly
local ticks = 0
S.anim.register("custom_test", {
  tick = function()
    ticks = ticks + 1
    return false, ticks < 3
  end,
})
S.anim_wake()
T.wait(1000, function() return ticks >= 3 end, "custom registered effect should tick")
S.anim.unregister("custom_test")
T.assert(S.anim.effects.custom_test == nil, "unregister should remove custom effect")
T.pass("anim: presets, live configure(), and extensible effect registry work cleanly")

-- 6. Staggered tool entrance with cross-line chaining
S.anim.set_preset("snappy")
S.hook = { state = "working", since = os.time(), updated = os.time() }
local b1 = { kind = "tool", id = "burst-t1", ts = "16:01", name = "Read", hint = "a.lua" }
local b2 = { kind = "tool", id = "burst-t2", ts = "16:01", name = "Read", hint = "b.lua" }
local b3 = { kind = "tool", id = "burst-t3", ts = "16:01", name = "Read", hint = "c.lua" }
S.items[#S.items + 1] = b1
S.items[#S.items + 1] = b2
S.items[#S.items + 1] = b3
anim.enter.enqueue(S, b1)
anim.enter.enqueue(S, b2)
anim.enter.enqueue(S, b3)
-- First tool lands immediately; subsequent tools in the burst stagger behind it
T.assert(anim.enter.visible(S, b1) == true, "first tool in burst should land immediately")
T.assert(anim.enter.visible(S, b2) == false and anim.enter.visible(S, b3) == false,
  "subsequent tools in burst should stagger instead of popping all at once")
-- When b2 releases, cross-line chaining immediately turns b1 solid (removes b1 from active enters)
T.wait(1000, function() return anim.enter.visible(S, b2) end, "second tool releases after stagger")
T.assert(not anim.enter.active(S, b1.id), "releasing tool 2 should chain tool 1 to solid immediately")
T.wait(1000, function()
  return anim.enter.visible(S, b3) and not anim.enter.active(S, b3.id)
end, "all burst tools finish entering cleanly")
T.pass("anim: tool burst staggers across lines and chains previous tools solid")

T.done()

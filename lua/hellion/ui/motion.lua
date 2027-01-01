-- How Hellion moves: its speeds and colours, given to the engine. What moves when is in passing.lua.
local motion = require("engine").motion
local M = {}
local out = motion.eases.out

-- shades between two colours, as highlights
local function lerp(a, b, p)
  local s = "#"
  for i = 2, 6, 2 do
    local x, y = tonumber(a:sub(i, i + 1), 16), tonumber(b:sub(i, i + 1), 16)
    s = s .. ("%02x"):format(math.floor(x + (y - x) * p + 0.5))
  end
  return s
end
local RAMPS = { -- name = { from, to, steps, more }
  Text = { "#353540", "#e4e4ef", 8 }, Thought = { "#322e42", "#c2bdd6", 8, { italic = true } }, Note = { "#32323a", "#a8a8b4", 8 },
  Breath = { "#4e4869", "#c4baf0", 12, { bold = true } }, Done = { "#c6ff99", "#73c936", 8, { bold = true } }, Failed = { "#ff969b", "#f43841", 8, { bold = true } },
  StatusFade = { "#322e42", "#9e95c7", 8, { bold = true } }, StatusDone = { "#c6ff99", "#9e95c7", 8, { bold = true } },
}
local function at(name, p) local n = RAMPS[name][3] return ("HellionMove%s%d"):format(name, math.floor(math.max(0, math.min(1, p)) * (n - 1) + 0.5) + 1) end
function M.highlights()
  for name, r in pairs(RAMPS) do
    for i = 1, r[3] do vim.api.nvim_set_hl(0, ("HellionMove%s%d"):format(name, i), vim.tbl_extend("force", { fg = lerp(r[1], r[2], (i - 1) / (r[3] - 1)) }, r[4] or {})) end
  end
end
vim.api.nvim_create_autocmd("ColorScheme", { group = vim.api.nvim_create_augroup("hellion.motion", {}), callback = M.highlights })

-- new text, a word at a time, the newest fading in
for _, name in ipairs({ "Text", "Thought", "Note" }) do
  motion.tints["hellion." .. name:lower()] = { ms = 160, chain = true, at = function(p) return at(name, out(p)) end }
end
motion.tints["hellion.done"] = { ms = 260, at = function(p, hl) return at(hl == "HellionToolError" and "Failed" or "Done", out(p)) end }

local FRAME = 33
local function pace_words(text, dt, x)
  if dt < FRAME - 2 then return 0 end
  local words = x.live and math.max(1, math.ceil(#text / 28)) or math.max(3, math.ceil(#text / 12))
  local i = 0
  for _ = 1, words do
    local _, e = text:find("%S+%s*", i + 1)
    if not e then return #text end
    -- (half a word waits for its rest, but not for long)
    if x.live and x.still < 120 and e == #text and text:find("%S$") then return i end
    i = e
  end
  return i
end
local function pace_chars(text, dt, x)
  if dt < FRAME - 2 then return 0 end
  local want = x.live and math.max(2, math.ceil(#text / 14)) or math.max(6, math.ceil(#text / 6))
  local i = math.min(#text, want)
  while i < #text and text:byte(i + 1) >= 0x80 and text:byte(i + 1) < 0xC0 do i = i + 1 end
  return i
end
local function pace_instant(text) return #text end

M.REVEAL_ORDER = { "word", "char", "instant" }
M.reveal = "word"
local REVEALS = { word = pace_words, char = pace_chars, instant = pace_instant }
function M.set_reveal(mode)
  mode = REVEALS[mode] and mode or "word"
  M.reveal = mode
  motion.paces["hellion.words"] = REVEALS[mode]
end
function M.cycle_reveal()
  for i, r in ipairs(M.REVEAL_ORDER) do
    if r == M.reveal then M.set_reveal(M.REVEAL_ORDER[i % #M.REVEAL_ORDER + 1]) return M.reveal end
  end
  M.set_reveal("word")
  return M.reveal
end
M.set_reveal("word")

local THOUGHT, TOOL, SPIN = 1600, 1200, 80
motion.beats["hellion.tool"] = { at = function(now) return at("Breath", motion.eases.breath(now % TOOL / TOOL)) end }
motion.beats["hellion.thought"] = { at = function(now)
  local p = now % THOUGHT / THOUGHT
  return at("Breath", motion.eases.breath(p)), p >= 0.25 and p < 0.75 and "∵" or "∴"
end }
motion.beats["hellion.status_fade"] = { at = function(_, _, arg, raw)
  if not arg or M.preset == "minimal" then return nil, nil, false end
  local p = (raw - arg.at) / motion.time(180)
  if p >= 1 then return nil, nil, false end
  return at(arg.done and "StatusDone" or "StatusFade", out(p)), nil, true
end }
local DOTS = { "⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏" }
M.SPIN = SPIN
function M.spinner(now) return DOTS[math.floor(now / SPIN) % #DOTS + 1] end
motion.beats["hellion.spinner"] = { at = function(now) return nil, M.spinner(now) end }

-- "snappy" is how it is above; the others differ from it. ms: of moves and tints, by name
M.PRESET_ORDER = { "snappy", "expressive", "minimal", "off" }
M.preset = "snappy"
M.presets = {
  snappy = { speed = 1 },
  expressive = { speed = 0.85, ms = { ["hellion.text"] = 260, ["hellion.thought"] = 260, ["hellion.note"] = 260, roll = 240, turn = 240, ["hellion.done"] = 320, come = 220 }, apart = 90 },
  minimal = { speed = 1.35, ms = { roll = 1, turn = 1, come = 1, ["hellion.done"] = 1 }, apart = 1 },
  off = { off = true },
}
local usual
function M.setup(name)
  name = M.presets[name] and name or "snappy"
  M.preset = name
  local x = M.presets[name]
  if not usual then
    usual = { apart = motion.moves.come.apart }
    for _, t in ipairs({ motion.moves, motion.tints }) do for k, v in pairs(t) do usual[k] = v.ms end end
  end
  motion.on, motion.speed = not x.off, x.speed or 1
  for _, t in ipairs({ motion.moves, motion.tints }) do for k, v in pairs(t) do v.ms = x.ms and x.ms[k] or usual[k] end end
  motion.moves.come.apart = x.apart or usual.apart
  M.highlights()
end
function M.cycle_preset()
  for i, p in ipairs(M.PRESET_ORDER) do
    if p == M.preset then M.setup(M.PRESET_ORDER[i % #M.PRESET_ORDER + 1]) return M.preset end
  end
  M.setup("snappy")
  return M.preset
end

return M

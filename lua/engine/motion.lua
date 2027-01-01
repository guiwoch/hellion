-- How things get shown over time. Time is always handed in, never read here. All of it may be changed and added to.
local M = { on = true, speed = 1, STEPS = 16 } -- (STEPS: shades between a colour and the page)

function M.time(ms) return math.max(1, ms / M.speed) end

-- how far along is it, for how far along it looks: 0 to 1 -> 0 to 1
M.eases = {
  out = function(p) local u = 1 - p return 1 - u * u * u end,
  in_out = function(p) if p < 0.5 then return 4 * p * p * p end local u = 2 - 2 * p return 1 - u * u * u / 2 end,
  breath = function(p) return (1 + math.cos(p * 2 * math.pi)) / 2 end,
}
local out, in_out = M.eases.out, M.eases.in_out

-- Paces: how many bytes of the waiting text to let out. dt: ms since it last let any out (0 is fine: it asks again).
-- x: { live = more is coming, still = ms since the last of it came }.
-- Relative to what waits, so a slow source looks calm and a fast one never falls behind.
M.paces = {
  words = function(text, dt)
    local want = math.max(1, math.ceil(#text * dt / 300), math.ceil(dt * 0.04))
    local _, e = text:find("^%S*%s*", want)
    return e or #text
  end,
  letters = function(text, dt)
    local want = math.max(1, math.ceil(#text * dt / 300), math.ceil(dt * 0.04))
    while want < #text and text:byte(want + 1) >= 0x80 and text:byte(want + 1) < 0xC0 do want = want + 1 end
    return want
  end,
}

-- Tints: colours over what is there, for a while. at(progress, the highlight below, if known) -> highlight.
-- As data.motion, or `when`: of new text; as { change = name } with a change: of what has another colour now.
-- chain: the newest makes those before it whole.
M.tints = {
  fade = { ms = 400, at = function(p) return "EngineFade" .. math.min(8, 1 + math.floor(p * 8)) end },
}
-- what happens to new text, unless the node says otherwise (data.motion)
M.when = { grow = "fade" }

-- Moves: rows that come and go (see gate.lua). at(progress) -> { old, new: how much of the rows that leave, and that
-- come, is there, 0 to 1; level: how far from the page's colour they are; edge: the same, of the last row only;
-- tail: of what is longer than the row before; tint: a highlight over the first row }
-- ahead: ms already gone when it begins. back: what comes is what was leaving. apart: ms between one thing and the next,
-- none waiting longer than `wait`; follows: begins when another move in the same place has ended; chain: the newest makes those before it whole.
M.moves = {
  roll = { ms = 210, ahead = 33, back = true, at = function(p, R)
    local e = out(p)
    return { old = 1 - e, new = e, edge = R.ghost > 0 and 0.25 or 0.5 }
  end },
  swap = { ms = 640, at = function(p)
    if p < 0.5 then return { old = 1, new = 0, level = 1 - in_out(p * 2) } end
    return { old = 0, new = 1, level = in_out(p * 2 - 1) }
  end },
  come = { ms = 180, apart = 75, wait = 360, chain = true, at = function(p) return { old = 0, new = 1, level = out(p) } end },
  join = { ms = 320, follows = true, at = function(p) return { old = 0, new = 1, level = in_out(p) } end },
  turn = { ms = 210, ahead = 33, at = function(p)
    local e = out(p)
    return e < 0.4 and { old = 1, new = 0 } or { old = 0, new = 1, tail = (e - 0.35) / 0.65 }
  end },
}

-- Beats: what looks different all the time. In a row's `over`, { beat, argument } stands for the highlight.
-- at(now, text, argument) -> highlight, text
M.BEAT = 33
M.beats = {}

return M

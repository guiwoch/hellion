-- How things get shown over time. Time is always handed in, never read here.
local M = {}

-- Paces: how many bytes of the waiting text to let out. Relative to what waits, so
-- a slow source looks calm and a fast one never falls behind.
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

-- Tints: colours of rows already there. at(progress 0..1) -> highlight
local STEPS = 8
M.tints = {
  fade = { ms = 400, at = function(p) return "EngineFade" .. math.min(STEPS, 1 + math.floor(p * STEPS)) end },
}
M.STEPS = STEPS

-- when something happens to a node, unless the node says otherwise (data.motion)
M.when = { grow = "fade" }

return M

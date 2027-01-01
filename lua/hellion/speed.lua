-- How fast an agent writes and how much it wrote: an estimate while text comes (about four characters to a token),
-- exact where the agent counts. Plain data; `now` in ms is handed in.
local M = {}
M.__index = M
local CHARS, WINDOW, STALE, EVERY = 4, 3000, 1500, 1000

function M.new() return setmetatable({ chars = 0, exact = 0, samples = {}, at = -1e9 }, M) end
function M:wrote(n, now)
  self.chars = self.chars + n
  self.samples[#self.samples + 1] = { now, n }
  if (self.said or "") == "" then self.at = -1e9 end -- (the first text shows at once)
end
function M:counted(n) -- all of this turn so far
  if n == self.exact then return end
  self.exact, self.chars, self.at = n, 0, -1e9
end
-- worked out once a second while live, so that it doesn't flicker; always fresh when live == false (turn ended)
function M:text(now, live)
  if live == nil then live = true end
  if live and now - self.at < EVERY then return self.said end
  self.at = now
  local s, out = self.samples, {}
  while s[1] and now - s[1][1] > WINDOW do table.remove(s, 1) end
  if live and s[1] and now - s[#s][1] < STALE then
    local n = 0
    for _, x in ipairs(s) do n = n + x[2] end
    out[1] = ("~%d tok/s"):format(math.floor(n / CHARS / math.max(1, (now - s[1][1]) / 1000) + 0.5))
  end
  local all = self.exact + self.chars / CHARS
  if all >= 1 then out[#out + 1] = "↓ " .. (self.exact > 0 and "" or "~") .. (all < 1000 and math.floor(all + 0.5) or ("%.1fk"):format(all / 1000)) .. " tok" end
  self.said = table.concat(out, " · ")
  return self.said
end
return M

-- Text streaming in: drawn as the markdown it will be (no grey draft that
-- reflows at the end); the working row is drawn
-- by every redraw, so it never blinks out between spinner frames, and says
-- the output tokens: a rate and a total, exact once a response says so.
vim.env.FAKE_PROFILE = "agy"
local root = vim.env.HELLION_ROOT
local T = dofile(root .. "/tests/lib.lua")
local S = T.start_hellion(root)
local api = vim.api

local tw, tb = T.win("Hellion transcript")
local cw, cb = T.win("Hellion compose")
T.assert(tw and tb and cw and cb, "windows not ready")
T.wait(5000, function() return S.acp and S.acp.session_id ~= nil end, "acp session_id")

local ns_spin = api.nvim_create_namespace("hellion_spin")
local function working_text()
  local last = api.nvim_buf_line_count(tb)
  local out = {}
  for _, m in ipairs(api.nvim_buf_get_extmarks(tb, ns_spin, { last - 1, 0 }, { last - 1, -1 }, { details = true })) do
    for _, c in ipairs(m[4].virt_text or {}) do out[#out + 1] = c[1] end
  end
  return table.concat(out)
end
local function lines() return api.nvim_buf_get_lines(tb, 0, -1, false) end
local function item()
  for i = #S.items, 1, -1 do
    local it = S.items[i]
    if it.kind == "text" and it.text:find("A heading", 1, true) then return it end
  end
end

api.nvim_buf_set_lines(cb, 0, -1, false, { "markdown please" })
S.send()

-- 0. Smooth fade-in trail: the newest buffered characters fade in at the end of the text
local function fresh_marks()
  local out = {}
  for _, m in ipairs(api.nvim_buf_get_extmarks(tb, S.ns, 0, -1, { details = true })) do
    if m[4].hl_group and m[4].hl_group:match("^HellionTextFade%d+$") then
      out[#out + 1] = { line = m[2] + 1, from = m[3], to = m[4].end_col, hl = m[4].hl_group }
    end
  end
  return out
end
local seen = 0
T.wait(4000, function()
  local f = fresh_marks()
  if #f == 0 then return false end
  local lines_ = api.nvim_buf_get_lines(tb, 0, -1, false)
  local last_text = 0
  for l = #lines_, 1, -1 do
    local m = S.marks[l]
    if m and m.kind == "text" and lines_[l]:find("%S") then last_text = l; break end
  end
  local lo, hi = math.huge, 0
  for _, x in ipairs(f) do lo, hi = math.min(lo, x.line), math.max(hi, x.line) end
  T.assert(hi == last_text, ("the dim piece should end on the last text line %d, ends on %d"):format(last_text, hi))
  T.assert(hi - lo <= 1, ("the dim piece spans lines %d-%d"):format(lo, hi))
  local last = f[#f]
  for _, x in ipairs(f) do if x.line == hi then last = x end end
  T.assert(last.to == #lines_[hi], "the dim piece should reach the end of its line")
  seen = seen + 1
  return seen >= 5
end, "the newest piece dim, at the end")
T.pass("only the newest piece of streaming text is dim, at its end")

-- 1. The working row says how fast the agent writes
T.wait(3000, function() return working_text():find("tok/s", 1, true) ~= nil end, "a token rate on the working row")
T.assert(working_text():find("↓ ~", 1, true), "an estimated total before the exact count: " .. working_text())
T.pass("the working row shows the token rate and an estimated total")

-- 2. While it is still live: already markdown, nothing grey
T.wait(4000, function() return T.find_line(tb, "two") ~= nil end, "the list streamed in")
local it = item()
T.assert(it and it.live, "the text should still be live")
local during = {}
for i, l in ipairs(lines()) do
  T.assert(not l:find("**", 1, true) and not l:match("^%s*# "), "raw markdown on line " .. i .. ": " .. l)
  if l:find("A heading", 1, true) then during.heading = l end
  if l:find("bold", 1, true) then during.bold = l end
end
T.assert(during.heading and during.bold, "heading and bold not drawn: " .. vim.inspect(lines()))
local ns = S.ns
for _, m in ipairs(api.nvim_buf_get_extmarks(tb, ns, 0, -1, { details = true })) do
  T.assert(m[4].hl_group ~= "HellionLive", "streaming text should not be greyed")
end
T.pass("streaming text is drawn as markdown, not as a grey draft")

-- 3. The working row: drawn by the redraw itself
S.redraw()
T.assert(working_text():find("working", 1, true), "the working row is blank right after a redraw: '" .. working_text() .. "'")
T.pass("the working row is drawn in the same pass as each redraw")

T.wait(3000, function() return working_text():find("↓ 321 tok", 1, true) ~= nil end, "the exact count")
T.pass("the total becomes exact when the response says its output tokens")

-- 4. At the end the text keeps its lines: nothing reflows
T.wait(6000, function() return S.effective() == "idle" and T.find_line(tb, "Got: markdown please") ~= nil end, "turn end")
local after = {}
for _, l in ipairs(lines()) do
  if l:find("A heading", 1, true) then after.heading = l end
  if l:find("bold", 1, true) then after.bold = l end
end
T.assert(after.heading == during.heading and after.bold == during.bold,
  "lines changed at the end: " .. vim.inspect({ during = during, after = after }))
T.assert(not working_text():find("working", 1, true), "the row should say done, not working: " .. working_text())
T.wait(1000, function() return #fresh_marks() == 0 end, "nothing should stay dim once the fade trail settles")
T.pass("finished text keeps the look it streamed in with")

T.done()

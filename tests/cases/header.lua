-- The top of the transcript: the logo starts on the first row, the session's
-- facts by it, and a height that holds whatever is known yet.
local root = vim.env.HELLION_ROOT
local T = dofile(root .. "/tests/lib.lua")

local S = T.start_hellion(root)
local header = require("hellion.header")
local LOGO = require("hellion.logo").WIDTH
local md = require("hellion.markdown")
local PRE = { { "  ", "Normal" } }
local early = #header.rows(S, 100, PRE)
T.wait(5000, function() return S.acp and S.acp.session_id ~= nil and S.effective() == "idle" end, "acp session_id")
local _, tb = T.win("Hellion transcript")

T.assert(T.lines(tb)[1]:find("\226[\160-\163]"), "the logo is not on the first row: " .. T.lines(tb)[1])
T.assert(T.find_line(tb, "fake-acp"), "no agent in the header:\n" .. T.text(tb))
T.assert(T.find_line(tb, "Opus medium"), "no model in the header:\n" .. T.text(tb))
T.pass("the header opens with the logo and says what the session is")

T.assert(early == #header.rows(S, 100, PRE), "the header changed height once the session was up")
T.pass("the header keeps its height as facts come in")

-- where a fact is: its row, and whether the logo (any Braille) is on it too
local function at(rows, text)
  for i, r in ipairs(rows) do
    if r.text:find(text, 1, true) then return i, r.text:find("\226[\160-\163]") ~= nil end
  end
end
S.cwd = "/srv/some/project"
local FACTS = { "h*fake-acp", "/srv/some/project", "Opus medium", "v" .. require("hellion.version") }
for _, c in ipairs({ { 140, true }, { LOGO + 21, true }, { LOGO + 20, false }, { LOGO, false }, { LOGO - 1, false }, { 30, false } }) do
  local w, side = c[1], c[2]
  local rows = header.rows(S, w, PRE)
  for _, f in ipairs(FACTS) do
    local l, by_logo = at(rows, f)
    -- (the version gets no row of its own)
    T.assert(l or (f == FACTS[4] and not side), ("%q is missing at width %d"):format(f, w))
    T.assert(not l or by_logo == side, ("%q at width %d: beside the logo is %s"):format(f, w, tostring(by_logo)))
  end
end
T.pass("the facts go beside the logo, or under it when they do not fit, each whole")

-- every agent, one Hellion has never heard of too, gets the same lines
local name = S.acp_label
for _, label in ipairs({ "claude", "agy", "codex", "newcomer" }) do
  S.acp_label = label
  local rows = header.rows(S, 140, PRE)
  local want = { "h*" .. label, "Opus medium", S.cwd, "v" .. require("hellion.version") }
  for i, text in ipairs(want) do
    T.assert(rows[i + 1].text:sub(-#text) == text, ("%s, line %d: want %q, got %q"):format(label, i, text, rows[i + 1].text))
  end
end
S.acp_label = name
T.pass("the header has the same lines for every agent")

S.cwd = "/srv/" .. ("deep/"):rep(40) .. "end"
for _, w in ipairs({ 30, LOGO - 1, LOGO, 60, 140 }) do
  for _, r in ipairs(header.rows(S, w, PRE)) do
    T.assert(md.width(r.text) <= w, ("a row wider than %d: %s"):format(w, r.text))
    for _, h in ipairs(r.hls) do
      T.assert(next(vim.api.nvim_get_hl(0, { name = h[3] })), "no such highlight: " .. h[3])
    end
  end
end
T.assert(header.rows(S, LOGO - 1, PRE)[1].text:find("h*", 1, true) == 1, "too narrow for the logo: only the facts")
T.assert(at(header.rows(S, 60, PRE), "deep/end"), "a long folder should keep its end")
T.pass("the header fits any width")

S.model_label = nil
S.acp.take_config({ { id = "model", currentValue = "x", options = { { value = "x", name = "Another" } } } })
T.assert(T.find_line(tb, "Another medium"), "a model you pick should show in the header:\n" .. T.text(tb))
T.pass("the header follows the model")

S.model_label, S.acp.config, S.acp.models = nil, {}, {}
S.acp.take_config({})
T.assert(T.find_line(tb, "default model"), "an agent that names no model should not look like it is connecting:\n" .. T.text(tb))
T.pass("an agent that names no model is on its default one")

require("hellion.config").values.palette = { gold = "Yellow" }
md.highlights()
T.assert(vim.api.nvim_get_hl(0, { name = "HellionLogo3" }).fg == vim.api.nvim_get_color_by_name("Yellow"),
  "a color given by name should reach the logo")
T.pass("the logo takes palette colors by name")
T.done()

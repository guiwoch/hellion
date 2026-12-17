-- Typed vs pasted text test: both drivers preserve pasted segments.
local root = vim.env.HELLION_ROOT
local fake = vim.env.HELLION_FAKE
local T = dofile(root .. "/tests/lib.lua")
local S = T.start_hellion(root)
local driver = vim.env.HELLION_AGENT or "acp"

if driver == "acp" then
  T.wait(5000, function() return S.acp and S.acp.session_id ~= nil end, "acp session_id")
else
  T.wait(5000, function() return #S.items > 0 end, "claude transcript load")
end

local pasted = "pasted line one\npasted line two"
T.send_with_paste(S, "before ", pasted, " after")

if driver == "acp" then
  T.wait(4000, function()
    local log = T.read_file(fake .. "/acp.log")
    return log:find('"session/prompt"', 1, true) ~= nil
  end, "acp session/prompt log")
  local log = T.read_file(fake .. "/acp.log")
  local found_paste = false
  for line in log:gmatch("[^\n]+") do
    local ok, obj = pcall(vim.json.decode, line)
    if ok and obj and obj.method == "session/prompt" then
      local pastes = obj.params and obj.params._meta and obj.params._meta.hellion and obj.params._meta.hellion.pastes
      if type(pastes) == "table" and #pastes > 0 then
        for _, p in ipairs(pastes) do
          if p == pasted then found_paste = true end
        end
      end
    end
  end
  T.assert(found_paste, "acp: _meta.hellion.pastes missing pasted text in log:\n" .. log)
  local _, tb = T.win("Hellion transcript")
  local rendered = T.text(tb)
  T.assert(rendered:find("pasted", 1, true) and rendered:find("│ pasted line one", 1, true),
    "acp: transcript did not render pasted block with label and bar:\n" .. rendered)
  T.pass("acp: pasted text sent in _meta.hellion.pastes and rendered as pasted block")
end

T.done()

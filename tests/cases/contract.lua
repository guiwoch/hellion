-- Contract conformance test: runs against every driver.
local root = vim.env.HELLION_ROOT
local T = dofile(root .. "/tests/lib.lua")
local notes = T.capture_notify()
local S = T.start_hellion(root)
local contract = require("hellion.contract")
local driver = vim.env.HELLION_AGENT or "acp"

if driver == "acp" then
  T.wait(5000, function() return S.acp and S.acp.session_id ~= nil end, "acp session_id")
  vim.wait(100) -- allow refresh_keys() / scheduled check()
else
  T.wait(5000, function() return #S.items > 0 end, "claude transcript load")
end

-- 1. Zero conformance problems
local rows, problems = contract.report(S)
T.assert(#problems == 0, driver .. " conformance problems: " .. table.concat(problems, "; "))
T.assert(#rows == #contract.FEATURES, "report row count mismatch")
T.pass(driver .. ": contract conformance clean (" .. #rows .. " features accounted for)")

-- 2. Every action key is mapped in transcript (and <leader>a* in compose)
local tw, tb = T.win("Hellion transcript")
local cw, cb = T.win("Hellion compose")
T.assert(tw and tb, "transcript window missing")
T.assert(cw and cb, "compose window missing")

local function has_map(buf, lhs)
  local norm = vim.api.nvim_replace_termcodes(lhs, true, false, true)
  for _, m in ipairs(vim.api.nvim_buf_get_keymap(buf, "n")) do
    if vim.api.nvim_replace_termcodes(m.lhs, true, false, true) == norm then return true end
  end
  return false
end

for _, f in ipairs(contract.FEATURES) do
  if f.kind == "action" and f.key then
    T.assert(has_map(tb, f.key), driver .. ": transcript missing key " .. f.key .. " (" .. f.id .. ")")
    if f.key:find("^<leader>a") then
      T.assert(has_map(cb, f.key), driver .. ": compose missing key " .. f.key .. " (" .. f.id .. ")")
    end
  end
end
T.pass(driver .. ": all action keys mapped")

-- 3. :HellionFeatures runs and prints every feature id
local before_n = #notes
vim.cmd("HellionFeatures")
T.assert(#notes > before_n, ":HellionFeatures did not notify")
local report_msg = notes[#notes].msg
for _, f in ipairs(contract.FEATURES) do
  T.assert(report_msg:find(f.id, 1, true), ":HellionFeatures missing " .. f.id)
end
T.pass(driver .. ": :HellionFeatures lists all features")

-- 4. Unsupported actions notify with their declared reason (e.g. voice under ACP)
for _, r in ipairs(rows) do
  if r.feature.kind == "action" and not r.ok then
    local n0 = #notes
    contract.action(S, r.feature.id)()
    T.assert(#notes > n0, driver .. ": unsupported action " .. r.feature.id .. " did not notify")
    T.assert(notes[#notes].msg:find(r.why, 1, true),
      driver .. ": notice for " .. r.feature.id .. " missing reason '" .. r.why .. "', got: " .. notes[#notes].msg)
    T.pass(driver .. ": unsupported action '" .. r.feature.id .. "' explains why")
  end
end

T.done()

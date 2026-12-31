-- Hellion in the Herdr app (herdr-core terminals). The app counts a
-- terminal as an agent once its program reports a status in OSC 7501:
--   ESC ] 7501 ; state=<idle|working|done|blocked>:app=<name>[:kind=..][:title=<base64>] ESC \
-- and `state=clear` takes it back (title and msg go in base64: plain, the
-- core drops the whole report). Hellion's nvim is the embedded one, its
-- stdout the UI's channel, so the report goes out through the UI to the
-- terminal (nvim_ui_send). The provider never reaches the terminal (its
-- output is the ACP pipe), so it can't speak for the pane.
--
-- The app is `hellion-<provider>` (hellion-claude, hellion-agy), as herdr
-- shows h*<provider>: Hellion, and what runs behind it. Plain `hellion`
-- until a session says which (the launcher). The app's programs.json gives
-- them their names and icons.
local events = require("hellion.events")
local M = {}

local cur = {} -- what was last reported: state, kind, provider, title
local sent

local function send(payload)
  if payload == sent then return end
  sent = payload
  pcall(vim.api.nvim_ui_send, "\027]7501;" .. payload .. "\027\\")
end

-- meta: only the provider or title changed. A `done` the app may already
-- have made idle (you looked) isn't sent again for that.
local function report(meta)
  if not cur.state or (meta and cur.state == "done") then return end
  local p = { "state=" .. cur.state, "app=" .. (cur.provider and ("hellion-" .. cur.provider) or "hellion") }
  if cur.state == "blocked" and cur.kind then p[#p + 1] = "kind=" .. cur.kind end
  if cur.title and cur.title ~= "" then p[#p + 1] = "title=" .. vim.base64.encode(cur.title) end
  send(table.concat(p, ":"))
end

-- state: idle, working or blocked (kind: permission or question). A turn
-- that ends goes out as `done`, as the app's own agents report it: the app
-- shows it until you look, then makes it idle itself.
local function state(st, kind)
  if st == "idle" and cur.state and cur.state ~= "idle" then st = "done" end
  cur.state, cur.kind = st, kind
  report()
end

function M.setup()
  if not (vim.env.HC_TERMINAL_SOCKET and vim.env.HC_TERMINAL_SOCKET ~= "") then return end
  events.on("state", state)
  events.on("session", function(_, provider)
    cur.provider = (provider and provider ~= "") and provider:gsub("[^%w_-]", "") or nil
    report(true)
  end)
  events.on("title", function(text) cur.title = text; report(true) end)
  vim.api.nvim_create_autocmd("VimLeavePre", {
    callback = function() if cur.state then cur = {}; send("state=clear") end end,
  })
  -- a UI that attaches later (or again) gets the current state
  vim.api.nvim_create_autocmd("UIEnter", {
    callback = function() sent = nil; report() end,
  })
  cur.title = require("hellion.title").get()
  state("idle")
end

return M

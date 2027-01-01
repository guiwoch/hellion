-- The list of what runs beside a conversation, in a window at its right. side.new(on): on(what, id): "look" (nil: the conversation), "stop", "stop all", "redraw".
local engine, tasks, sync = require("engine"), require("hellion.ui.tasks"), require("hellion.ui.sync")
local api = vim.api
local S = {}
S.__index = S
local KEYS = { ["<CR>"] = "look", x = "stop", X = "stop all", H = "all", ["?"] = "help", ["<leader>at"] = "close" }
local SAYS = { look = "Show it in the conversation's window", stop = "Stop it", ["stop all"] = "Stop all agents", all = "Show / hide the ended ones", help = "Show / hide the keys", close = "Close the list" }

function S.new(on) return setmetatable({ on = on, state = {} }, S) end
function S:is_open() return self.win ~= nil and api.nvim_win_is_valid(self.win) end

-- x: fields of the state (see tasks.lua) that are others now
function S:show(x)
  for k, v in pairs(x or {}) do self.state[k] = v end
  if not self:is_open() then return end
  local after = tasks.describe(self.state)
  self.doc:apply(sync(self.nodes, after))
  self.nodes = after
  vim.wo[self.win].statusline = "%#HellionRule#── %#HellionDim#tasks" .. (self.state.all and " · all" or "") .. " %#HellionRule#%="
end

-- beside: the conversation's window
function S:open(beside)
  if not self:is_open() then
    local buf = api.nvim_create_buf(false, true)
    vim.bo[buf].bufhidden = "wipe"
    self.win = api.nvim_open_win(buf, true, { split = "right", win = beside, width = math.max(36, math.min(56, math.floor(api.nvim_win_get_width(beside) / 4))) })
    self.doc, self.nodes = engine.new(), {}
    self.view = self.doc:view({ win = self.win, keys = KEYS, says = SAYS, on = function(e) return self:press(e) end })
    for k, v in pairs({ number = false, relativenumber = false, signcolumn = "no", foldcolumn = "0", wrap = false, spell = false, list = false, cursorline = true, winfixwidth = true,
      fillchars = "stl:─,stlnc:─,eob: ", winhighlight = "StatusLine:HellionRule,StatusLineNC:HellionRule" }) do api.nvim_set_option_value(k, v, { win = self.win, scope = "local" }) end
  end
  self:show()
  api.nvim_set_current_win(self.win)
  self.doc:go(self.view, self.state.shown or "session")
end
function S:close() if self:is_open() then api.nvim_win_close(self.win, true) end self.win = nil end

function S:press(e)
  local id = (e.node or ""):gsub("/.*", "")
  if e.action == "close" then self:close()
  elseif e.action == "all" or e.action == "help" then self:show({ [e.action] = not self.state[e.action] })
  elseif e.action == "stop all" then self.on("stop all")
  elseif id == "session" then if e.action == "look" then self.on("look") end
  else for _, t in ipairs(self.state.tasks or {}) do if t.id == id then return self.on(e.action, id) end end end
end

return S

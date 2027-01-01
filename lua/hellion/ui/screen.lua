-- One session on screen: the conversation, the line of facts, the box. Everything one wants goes out by opts.on(what, …):
-- "send" (message) -> true when taken, "answer" (item, picks), "open" (item), "changed" (the draft), and keys of opts.keys.
-- What happens comes in by s:show (see window.lua) and s:facts (see bar.lua).
local window, box, bar = require("hellion.ui.window"), require("hellion.ui.box"), require("hellion.ui.bar")
local blocks, motion = require("engine").blocks, require("hellion.ui.motion")
local api = vim.api
local S = {}
S.__index = S

function S.new(opts)
  local s = setmetatable({ on = opts.on or function() end, known = {} }, S)
  s.win = opts.win or api.nvim_get_current_win()
  vim.o.laststatus = 0
  s.talk = window.new(vim.tbl_extend("force", opts, { win = s.win, keys = vim.tbl_extend("force", { i = "write", a = "write" }, opts.keys or {}), on = function(what, ...)
    if what == "write" then
      local it, q = ...
      if type(q) == "number" then return s:write_answer(it, q) end
      return s.box:focus()
    end
    return s.on(what, ...)
  end }))
  for k, v in pairs({ spell = false, colorcolumn = "", winhighlight = "StatusLine:HellionRule,StatusLineNC:HellionRule" }) do api.nvim_set_option_value(k, v, { win = s.win, scope = "local" }) end
  s.box = box.new({ win = s.win, commands = opts.commands, clip = opts.clip, on = function(what, ...)
    if what == "leave" then return s:leave()
    elseif what == "answer" then
      local text, asked = ...
      s.talk:wrote(asked.item, asked.q, text)
      return s:leave()
    elseif what == "unasked" then
      local was = s.before
      s.before = nil
      return s.talk:show({ status = was })
    end
    return s.on(what, ...)
  end })
  for lhs, action in pairs(opts.keys or {}) do -- (those of the session are the box's too)
    if lhs:lower():find("^<leader>") then vim.keymap.set("n", lhs, function() s.on(action) end, { buffer = s.box.buf, desc = (opts.says or {})[action] }) end
  end
  s.group = api.nvim_create_augroup("hellion.screen" .. s.win, {})
  api.nvim_create_autocmd("CursorMoved", { group = s.group, buffer = s.talk.view.buf, callback = function() s:line() end })
  api.nvim_create_autocmd({ "WinResized", "VimResized" }, { group = s.group, callback = function() s:line() end })
  api.nvim_set_current_win(s.win)
  s:facts(opts.facts)
  return s
end

function S:write_answer(it, q)
  local asked = it.ask.questions[q]
  if self.before == nil then self.before = self.talk.state.status or false end -- (false: nothing was said)
  self.box:ask({ item = it, q = q })
  self.talk:show({ status = { state = "answering", header = asked and asked.header } })
end

-- to the conversation's end, where what one sent is
function S:leave()
  api.nvim_set_current_win(self.win)
end

function S:show(x, act)
  if self.box.asked and x.items then
    local qid = self.box.asked.item and self.box.asked.item.question
    if qid then
      local waiting = false
      for _, it in ipairs(x.items) do if it.question == qid and not it.output then waiting = true break end end
      if not waiting then self.box:unask() end
    end
  end
  if x.status ~= nil and self.before ~= nil then self.before = x.status x = vim.tbl_extend("force", x, {}) x.status = nil end -- (one is writing an answer: that stays said)
  self.talk:show(x, act)
end
function S:panel(p) self.talk:panel(p) end -- (see panel.lua)
function S:repanel(x) self.talk:repanel(x) end
function S:look(view, items) self.talk:look(view, items) end -- (a task instead of the conversation)
-- for another session
function S:fresh(x)
  self.box:unask()
  self.before = nil
  self.box:set("")
  self.talk:fresh(x)
  self.known = {}
  self:facts({})
end
function S:to_end() self.talk.doc:to_end(self.talk.view) end

function S:facts(x)
  self.known = vim.tbl_extend("force", self.known, x or {})
  self:line()
  local busy = (self.known.agents or 0) + (self.known.shells or 0) > 0
  if busy and not self.turning then
    self.turning = vim.uv.new_timer()
    self.turning:start(0, motion.SPIN, vim.schedule_wrap(function() if self.turning then self:line() end end))
  elseif not busy then self:rest() end
end
function S:rest() if self.turning then self.turning:stop() self.turning:close() self.turning = nil end end
function S:line()
  if not api.nvim_win_is_valid(self.win) then return end
  local at = ("%d/%d"):format(api.nvim_win_get_cursor(self.win)[1], api.nvim_buf_line_count(api.nvim_win_get_buf(self.win)))
  self.known.sign = motion.spinner(vim.uv.now())
  local l = bar.line(self.known, api.nvim_win_get_width(self.win), at, os.time(), blocks.width)
  if l ~= self.drawn then self.drawn = l vim.wo[self.win].statusline = l end
end

function S:close()
  self:rest()
  self.talk:close() self.box:close()
  api.nvim_del_augroup_by_id(self.group)
end

return S

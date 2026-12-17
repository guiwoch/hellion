-- Shared helpers for Hellion headless driver tests.
local api = vim.api
local M = {}

local out_path = vim.env.HT_OUT

local function emit(line)
  if out_path and out_path ~= "" then
    local f = io.open(out_path, "a")
    if f then f:write(line .. "\n"); f:close() end
  else
    io.write(line .. "\n")
    io.flush()
  end
end

function M.pass(msg)
  emit("PASS " .. (msg or ""))
end

function M.fail(msg)
  emit("FAIL " .. (msg or ""))
  vim.cmd("cquit! 1")
end

function M.assert(cond, msg)
  if not cond then M.fail(msg or "assertion failed") end
  return cond
end

-- Errors nvim reports without stopping the test (a failing callback, an E-number
-- from a command) land in v:errmsg and the message history; any of them fails
-- the test at done(), so a test cannot pass over a crash it never looked for.
vim.v.errmsg = ""
local function errors()
  local found = {}
  if vim.v.errmsg ~= "" then found[#found + 1] = vim.v.errmsg end
  local ok, msgs = pcall(vim.fn.execute, "messages")
  for _, l in ipairs(ok and vim.split(msgs, "\n") or {}) do
    if l:match("E%d+:") or l:match("^Error") or l:match("stack traceback") then
      found[#found + 1] = l
    end
  end
  return found
end

function M.done()
  local errs = errors()
  if #errs > 0 then M.fail("nvim reported errors:\n  " .. table.concat(errs, "\n  ")) end
  vim.cmd("qa!")
end

function M.wait(ms, fn, label)
  local ok = vim.wait(ms, fn, 30)
  if not ok then M.fail("timeout (" .. ms .. "ms): " .. (label or "")) end
  return true
end

function M.win(pat)
  for _, w in ipairs(api.nvim_list_wins()) do
    local b = api.nvim_win_get_buf(w)
    local name = api.nvim_buf_get_name(b)
    if name:find(pat, 1, true) then return w, b end
  end
end

function M.lines(buf)
  return api.nvim_buf_get_lines(buf, 0, -1, false)
end

function M.text(buf)
  return table.concat(M.lines(buf), "\n")
end

function M.find_line(buf, pat)
  for i, l in ipairs(M.lines(buf)) do
    if l:find(pat, 1, true) then return i, l end
  end
end

function M.goto_pat(win, pat)
  local buf = api.nvim_win_get_buf(win)
  local l = M.find_line(buf, pat)
  M.assert(l, "pattern not found in buffer: " .. pat)
  api.nvim_set_current_win(win)
  api.nvim_win_set_cursor(win, { l, 0 })
  return l
end

function M.keys(lhs)
  local tc = api.nvim_replace_termcodes(lhs, true, false, true)
  api.nvim_feedkeys(tc, "mx", false)
end

function M.capture_notify()
  local list = {}
  local orig = vim.notify
  vim.notify = function(msg, level, opts)
    list[#list + 1] = { msg = tostring(msg), level = level }
    return orig(msg, level, opts)
  end
  return list
end

function M.start_hellion(root)
  package.path = root .. "/lua/?.lua;" .. root .. "/lua/?/init.lua;" .. package.path
  return require("hellion").start({ root = root })
end

function M.read_file(path)
  local f = io.open(path, "r")
  if not f then return "" end
  local s = f:read("*a")
  f:close()
  return s
end

-- Type `before`, paste `pasted` via vim.paste (marking it as pasted in compose),
-- type `after`, then send via S.send().
function M.send_with_paste(S, before, pasted, after)
  local cw, cb = M.win("Hellion compose")
  M.assert(cw and cb, "compose window not found")
  api.nvim_set_current_win(cw)
  api.nvim_buf_set_lines(cb, 0, -1, false, { before or "" })
  api.nvim_win_set_cursor(cw, { 1, #(before or "") })
  if pasted and pasted ~= "" then
    vim.paste(vim.split(pasted, "\n", { plain = true }), -1)
  end
  if after and after ~= "" then
    local last = api.nvim_buf_line_count(cb)
    local line = api.nvim_buf_get_lines(cb, last - 1, last, false)[1] or ""
    api.nvim_buf_set_text(cb, last - 1, #line, last - 1, #line, { after })
  end
  S.send()
end

return M

-- A connection to a running nvim over its socket: calls, and what it sends.
local M = {}

-- on(method, args) gets every notification. Returns nil, error if it can't connect.
function M.connect(socket, on)
  local pipe = vim.uv.new_pipe(false)
  local ext = {}
  for i = 0, 2 do ext[i] = function(_, data) return data end end -- buffer, window, tabpage ids
  local unpack = vim.mpack.Unpacker({ ext = ext })
  local c, last, answers, state = { closed = false }, 0, {}, nil

  local function read(err, data)
    if err or not data then c.closed = true return end
    local pos = 1
    while pos <= #data do
      local msg
      msg, pos = unpack(data, pos)
      if msg == nil then break end -- the rest comes with the next chunk
      if msg[1] == 1 then
        local cb = answers[msg[2]]
        answers[msg[2]] = nil
        if cb then cb(msg[3] ~= vim.NIL and msg[3] or nil, msg[4]) end
      elseif msg[1] == 2 then
        on(msg[2], msg[3])
      end
    end
  end

  pipe:connect(socket, function(err)
    state = err or true
    if not err then pipe:read_start(read) end
  end)
  vim.wait(2000, function() return state ~= nil end, 1)
  if state ~= true then return nil, "can't connect to " .. socket .. ": " .. tostring(state or "no answer") end

  function c.send(method, args, cb)
    if c.closed or pipe:is_closing() then if cb then cb("connection closed") end return end
    last = last + 1
    answers[last] = cb
    pipe:write(vim.mpack.encode({ 0, last, method, args }))
  end

  -- waits for the answer; error, or nil and the result
  function c.call(method, args)
    local done, err, res
    c.send(method, args, function(e, r) done, err, res = true, e, r end)
    vim.wait(3000, function() return done or c.closed end, 1)
    if not done then return "no answer to " .. method end
    return err and (type(err) == "table" and err[2] or tostring(err)) or nil, res
  end

  function c.close()
    if not pipe:is_closing() then pipe:close() end
    c.closed = true
  end
  return c
end

return M

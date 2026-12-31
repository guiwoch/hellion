-- What happens in Hellion, for the parts that are not its core
-- (lua/hellion/integrations/): the core says what happens, an integration
-- listens. Hellion runs the same with none loaded.
--
--   viewer (S)               a session viewer started
--   state (state, kind)      idle, working or blocked (kind: permission or question)
--   session (sid, provider)  the session shown changed
--   title (text)             the terminal title changed
--   provider_env (env)       filter: the environment a provider runs in
local M = { on_ = {} }

function M.on(name, fn)
  M.on_[name] = M.on_[name] or {}
  table.insert(M.on_[name], fn)
end

function M.emit(name, ...)
  for _, fn in ipairs(M.on_[name] or {}) do
    local ok, err = pcall(fn, ...)
    if not ok then vim.notify("hellion " .. name .. ": " .. tostring(err), vim.log.levels.WARN) end
  end
end

-- each listener gets the value and gives it back, changed or not
function M.filter(name, value)
  for _, fn in ipairs(M.on_[name] or {}) do
    local ok, res = pcall(fn, value)
    if ok and res ~= nil then value = res end
  end
  return value
end

return M

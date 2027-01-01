-- The user's config: ~/.config/hellion/init.lua ($HELLION_CONFIG overrides the
-- path), a Lua file returning a table. It is the only thing Hellion reloads by
-- itself: a change applies in place, without restarting the session. Core code
-- loads only at start or on :HellionReload.
--
--   return {
--     palette = { yellow = "#ffcc00" },          -- names in markdown.lua's C
--     highlights = { HellionCode = { fg = "#cc8c3c", italic = true } },
--     max_width = 110,                           -- cap on transcript text width (0, the default: the window's)
--     max_output = 80,                           -- tool output lines shown
--   }
--
-- (Not "settings": those are a session's model/effort, kept over a reload.)
local M = {}

local DEFAULTS = { palette = {}, highlights = {}, max_width = 0, max_output = 60 }
local TYPES = { palette = "table", highlights = "table", max_width = "number", max_output = "number" }

M.values = vim.deepcopy(DEFAULTS)
local listeners = {}

function M.path()
  local p = vim.env.HELLION_CONFIG
  if p and p ~= "" then return p end
  local base = vim.env.XDG_CONFIG_HOME
  if not base or base == "" then base = vim.fn.expand("~/.config") end
  return base .. "/hellion/init.lua"
end

-- Reads the file and checks it. Returns the values, or nil and an error; a
-- missing file is not an error (the defaults).
local function read()
  local path = M.path()
  if not vim.uv.fs_stat(path) then return vim.deepcopy(DEFAULTS) end
  local chunk, err = loadfile(path)
  if not chunk then return nil, err end
  local ok, user = pcall(chunk)
  if not ok then return nil, path .. ": " .. tostring(user) end
  if user == nil then user = {} end
  if type(user) ~= "table" then return nil, path .. ": should return a table, got " .. type(user) end
  for k, v in pairs(user) do
    if not TYPES[k] then return nil, path .. ": unknown key '" .. tostring(k) .. "'" end
    if type(v) ~= TYPES[k] then
      return nil, path .. ": '" .. k .. "' should be a " .. TYPES[k] .. ", got " .. type(v)
    end
  end
  return vim.tbl_deep_extend("force", vim.deepcopy(DEFAULTS), user)
end

-- Loads the config. On an error the values in use stay, and it says why.
function M.load()
  local v, err = read()
  if not v then
    vim.notify("Hellion config not applied:\n" .. tostring(err), vim.log.levels.ERROR)
    return false, err
  end
  M.values = v
  return true
end

-- fn(values) runs after every successful reload.
function M.on_change(fn) listeners[#listeners + 1] = fn end
function M.off_change(fn)
  for i = #listeners, 1, -1 do if listeners[i] == fn then table.remove(listeners, i) end end
end

local watcher, timer
-- Watches the config's folder (editors save by replacing the file, which a
-- watch on the file itself would lose). Safe to call twice.
function M.watch()
  if watcher then return end
  local path = M.path()
  local dir, name = vim.fs.dirname(path), vim.fs.basename(path)
  if not vim.uv.fs_stat(dir) then return end
  timer = vim.uv.new_timer()
  watcher = vim.uv.new_fs_event()
  watcher:start(dir, {}, function(_, fname)
    if fname ~= name then return end
    timer:start(200, 0, vim.schedule_wrap(function()
      if M.load() then
        for _, fn in ipairs(listeners) do
          local ok, err = pcall(fn, M.values)
          if not ok then vim.notify("Hellion config: " .. tostring(err), vim.log.levels.ERROR) end
        end
      end
    end))
  end)
end

-- Loads the config and keeps it applied: what hellion.lua runs at start.
local set_up = false
function M.setup()
  if set_up then return end
  set_up = true
  M.load()
  M.on_change(function() require("hellion.markdown").highlights() end)
  M.watch()
end

return M

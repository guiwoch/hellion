-- Hellion's nvim, part by part. One that breaks is named and left out; the rest goes on.
local M = { PARTS = { "options", "plugins", "keys" } }

function M.load()
  for _, name in ipairs(M.PARTS) do
    local ok, why = xpcall(function() require("hellion.setup." .. name)() end, debug.traceback)
    if not ok then vim.schedule(function() vim.notify(("Hellion goes on without its %s:\n%s"):format(name, why), vim.log.levels.ERROR) end) end
  end
end

-- How each provider's agent is started, as the daemon reads it. Returns the file.
local function providers(root, home)
  local file = home .. "/providers.json"
  local text = vim.json.encode(require("hellion.provider").commands(root))
  local f = io.open(file)
  local was = f and f:read("a")
  if f then f:close() end
  if was ~= text then
    vim.fn.mkdir(home, "p", tonumber("700", 8))
    local tmp = file .. ".tmp." .. vim.fn.getpid()
    f = assert(io.open(tmp, "w"))
    f:write(text) f:close()
    assert(os.rename(tmp, file))
  end
  return file
end

-- What to open is in HELLION_SESSION, else HELLION_PROVIDER and HELLION_FOLDER (see hellion-next). Without a provider one is asked.
local function asked()
  local x = {}
  for _, k in ipairs({ "session", "provider", "folder" }) do
    local name = "HELLION_" .. k:upper()
    x[k] = vim.env[name] ~= "" and vim.env[name] or nil
    vim.env[name] = nil -- (an nvim within this one is not asked the same)
  end
  if x.session then return { session = x.session } end
  return { provider = x.provider, folder = x.folder or vim.fn.getcwd() }
end

function M.start(root)
  M.load()
  require("hellion.config").setup()
  require("hellion.markdown").highlights()
  require("hellion.ui.motion").setup("snappy")
  require("hellion.integrations").load()
  if vim.env.HELLION_GALLERY then M.gallery = require("hellion.gallery").start() return end
  local open = asked()
  open.root = root
  local installed = vim.fs.joinpath(root, "bin/helliond")
  local built = vim.fs.joinpath(root, "daemon/target/release/helliond")
  open.daemon = { vim.env.HELLION_DAEMON or (vim.uv.fs_stat(installed) and installed) or (vim.uv.fs_stat(built) and built) or "helliond" }
  open.env = { HELLION_PROVIDERS = vim.env.HELLION_PROVIDERS or providers(root, require("hellion.daemon.link").home()) }
  vim.api.nvim_create_autocmd("VimLeavePre", { callback = function()
    if M.app then pcall(function() M.app:save() end) end
    if M.launcher then pcall(function() M.launcher:close() end) end
  end })
  local function go() M.app = require("hellion.app").open(open) end
  if open.session or open.provider then return go() end
  require("hellion.title").set(nil)
  M.launcher = require("hellion.launcher").open({ root = root, folder = open.folder, daemon = open.daemon, env = open.env, on_open = function(x)
    M.launcher = nil
    open = vim.tbl_extend("force", open, x)
    go()
  end })
end

return M

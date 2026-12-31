-- Provider accounts: a provider whose agent takes its account from a config
-- folder named by an env var (Claude: CLAUDE_CONFIG_DIR, ~/.claude and
-- ~/.claude-<name>) can run on any of the folders found. Providers are listed
-- in M.providers; one not listed has a single account and is never asked.
local M = {}

local cache = {}

local function norm_dir(p)
  if not p or p == "" then return nil end
  p = vim.fn.expand(p)
  p = p:gsub("/+$", "")
  return p ~= "" and p or nil
end

local function home_dir()
  return norm_dir(vim.env.HOME) or norm_dir(vim.uv.os_homedir()) or ""
end

-- Cached by mtime and size: the status rule asks on every redraw.
local function read_json(path)
  if not path then return nil end
  local st = vim.uv.fs_stat(path)
  if not st or st.type ~= "file" then
    cache[path] = nil
    return nil
  end
  local mtime = (st.mtime and st.mtime.sec or 0) * 1000000000 + (st.mtime and st.mtime.nsec or 0)
  local hit = cache[path]
  if hit and hit.mtime == mtime and hit.size == st.size then return hit.data end
  local f = io.open(path, "rb")
  if not f then return nil end
  local raw = f:read("*a")
  f:close()
  local ok, data = pcall(vim.json.decode, raw or "")
  data = ok and type(data) == "table" and data or nil
  cache[path] = { mtime = mtime, size = st.size, data = data }
  return data
end

-- Claude keeps the login in .claude.json: ~/.claude.json for ~/.claude,
-- <dir>/.claude.json for any other folder.
local function claude_meta(dir)
  local path = dir and (dir .. "/.claude.json") or (home_dir() .. "/.claude.json")
  local data = read_json(path)
  local oa = data and type(data.oauthAccount) == "table" and data.oauthAccount or nil
  local info = {}
  if oa then
    if type(oa.emailAddress) == "string" and oa.emailAddress ~= "" then info.email = oa.emailAddress end
    if type(oa.organizationName) == "string" and oa.organizationName ~= "" then info.org = oa.organizationName end
    if type(oa.organizationType) == "string" and oa.organizationType ~= "" then
      info.plan = oa.organizationType:gsub("^claude_", "")
    end
  end
  return info
end

-- env: the variable naming the account folder; dir: the default folder's name
-- in $HOME, others being <dir>-<name>; meta(dir, nil for the default): what
-- the folder says of its login ({ email, org, plan }), optional.
M.providers = {
  claude = { env = "CLAUDE_CONFIG_DIR", dir = ".claude", meta = claude_meta },
  codex = { env = "CODEX_HOME", dir = ".codex" },
}

local function spec_of(provider)
  return provider and M.providers[provider] or nil
end

function M.supports(provider)
  return spec_of(provider) ~= nil
end

local function default_dir(spec)
  local home = home_dir()
  return home ~= "" and (home .. "/" .. spec.dir) or nil
end

-- nil for the default folder, else the normalised path
local function canon(spec, dir)
  dir = norm_dir(dir)
  if not dir or dir == default_dir(spec) then return nil end
  return dir
end

local function make_entry(provider, spec, dir, active)
  local name
  if not dir then
    name = "default"
  else
    local prefix = (default_dir(spec) or "") .. "-"
    name = (dir:sub(1, #prefix) == prefix and #dir > #prefix) and dir:sub(#prefix + 1)
      or vim.fn.fnamemodify(dir, ":t")
  end
  local meta = spec.meta and spec.meta(dir) or {}
  return {
    provider = provider,
    env = spec.env,
    name = name,
    config_dir = dir,
    is_default = dir == nil,
    current = (dir or "") == (active or ""),
    email = meta.email,
    org = meta.org,
    plan = meta.plan,
  }
end

-- The account the provider's agent would start on now (its env var).
function M.current(provider)
  local spec = spec_of(provider)
  if not spec then return nil end
  local active = canon(spec, vim.env[spec.env])
  return make_entry(provider, spec, active, active)
end

-- Every account found: the default folder, each <dir>-<name> folder, and a
-- custom folder the env var names.
function M.list(provider)
  local spec = spec_of(provider)
  if not spec then return {} end
  local home = home_dir()
  local active = canon(spec, vim.env[spec.env])
  local dirs, seen = {}, {}
  local function push(d)
    local key = d or ""
    if seen[key] then return end
    seen[key] = true
    dirs[#dirs + 1] = key
  end

  local def = default_dir(spec)
  if (def and vim.uv.fs_stat(def)) or active == nil then push(nil) end

  if home ~= "" then
    local extras = {}
    local prefix = spec.dir .. "-"
    local handle = vim.uv.fs_scandir(home)
    if handle then
      while true do
        local name, typ = vim.uv.fs_scandir_next(handle)
        if not name then break end
        if name:sub(1, #prefix) == prefix and #name > #prefix then
          local p = home .. "/" .. name
          if typ == "directory" or ((typ == nil or typ == "link") and (vim.uv.fs_stat(p) or {}).type == "directory") then
            extras[#extras + 1] = p
          end
        end
      end
    end
    table.sort(extras)
    for _, p in ipairs(extras) do push(p) end
  end
  if active then push(active) end

  local out = {}
  for _, d in ipairs(dirs) do
    out[#out + 1] = make_entry(provider, spec, d ~= "" and d or nil, active)
  end
  return out
end

-- Resolve a query: "default", an account name, or a folder path; unless
-- exact, also "next"/"toggle"/"switch"/"-" and an email or org substring.
function M.find(provider, query, exact)
  local spec = spec_of(provider)
  if not spec or type(query) ~= "string" then return nil end
  local q = vim.trim(query)
  if q == "" then return nil end
  local lq = q:lower()
  local list = M.list(provider)
  if not exact and (lq == "toggle" or lq == "switch" or lq == "next" or lq == "-") then
    if #list < 2 then return list[1] end
    for i, a in ipairs(list) do
      if a.current then return list[(i % #list) + 1] end
    end
    return list[1]
  end
  local is_path = q:find("/", 1, true) ~= nil or q:sub(1, 1) == "~"
  local as_dir = is_path and canon(spec, q) or nil
  for _, a in ipairs(list) do
    if a.name:lower() == lq then return a end
    if is_path and (a.config_dir or "") == (as_dir or "") then return a end
  end
  if is_path and vim.fn.isdirectory(vim.fn.expand(q)) == 1 then
    return make_entry(provider, spec, as_dir, canon(spec, vim.env[spec.env]))
  end
  if exact then return nil end
  for _, a in ipairs(list) do
    local hay = table.concat({ a.name, a.email or "", a.org or "" }, " "):lower()
    if hay:find(lq, 1, true) then return a end
  end
  return nil
end

-- Point the provider's agent at the account: the env var it inherits.
function M.apply(a)
  if not a then return end
  vim.env[a.env] = a.config_dir
end

-- `hellion -a NAME`: every provider with an account by that name (or folder)
-- starts on it. Returns how many providers had one.
function M.apply_named(query)
  local n = 0
  for provider in pairs(M.providers) do
    local a = M.find(provider, query, true)
    if a then
      M.apply(a)
      n = n + 1
    end
  end
  return n
end

-- What `hellion -a` takes to come back to this account: its name when the
-- folder is the provider's own <dir>-<name>, else the folder.
function M.arg(a)
  if not a then return nil end
  if a.is_default then return "default" end
  local spec = spec_of(a.provider)
  local def = spec and default_dir(spec)
  if def and a.config_dir == def .. "-" .. a.name then return a.name end
  return a.config_dir
end

-- VAR=value lines for hellion.sh's restart loop: every provider's account as
-- the agents here have it (an account picked in the launcher lives only in
-- this nvim), `override` replacing its provider's; an empty value unsets. The
-- -a request is cleared so it can't undo a later switch.
function M.env_lines(override)
  local names = vim.tbl_keys(M.providers)
  table.sort(names)
  local out = {}
  for _, provider in ipairs(names) do
    local spec = M.providers[provider]
    local v = vim.env[spec.env]
    if override and override.provider == provider then v = override.config_dir end
    if v and v:find("\n", 1, true) then v = nil end
    out[#out + 1] = spec.env .. "=" .. (v or "")
  end
  out[#out + 1] = "HELLION_ACCOUNT="
  return out
end

-- "user@example.com · Org · team", for pickers.
function M.describe(a)
  if not a then return "" end
  local bits = {}
  if a.email then bits[#bits + 1] = a.email end
  if a.org and (not a.email or not a.org:lower():find(a.email:lower(), 1, true)) then
    bits[#bits + 1] = a.org
  end
  if a.plan then bits[#bits + 1] = a.plan end
  if #bits == 0 then
    local spec = spec_of(a.provider)
    bits[#bits + 1] = a.config_dir or (spec and ("~/" .. spec.dir)) or a.name
  end
  return table.concat(bits, " · ")
end

-- Whether the status rule names the account: a named one, a known email, or
-- more than one to choose from.
function M.visible(a)
  if not a then return false end
  if not a.is_default then return true end
  if a.email then return true end
  return #M.list(a.provider) > 1
end

-- Short label for narrow spaces (named account -> name; default -> email local
-- part or "default").
function M.short(a)
  if not a then return "" end
  if not a.is_default then return a.name end
  if a.email then return a.email:match("^([^@]+)") or a.email end
  return a.name
end

-- Display label: "work (user@org.com)", or the email for the default.
function M.label(a, compact)
  if not M.visible(a) then return nil end
  if compact then return M.short(a) end
  if a.is_default then return a.email or a.name end
  return a.email and (a.name .. " (" .. a.email .. ")") or a.name
end

return M

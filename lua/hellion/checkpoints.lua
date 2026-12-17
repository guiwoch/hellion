-- Code checkpoints for rewind, the same for every provider.
--
-- What a rewind puts back is what the agent's edit tools changed, anywhere on
-- disk, recorded only from exact information: the file as it was before the
-- tool ran. Where that comes from is the ACP driver's business (an agent's
-- diff that holds whole files, or an adapter extension that passes the old
-- file along); this module only keeps it. A change without exact information
-- is recorded as such, and a rewind names it instead of guessing. A shell
-- command's changes are recorded too, from Hellion's own compare of the disk
-- before and after it (shell_edits.lua).
--
-- Per session, under $XDG_STATE_HOME/hellion/checkpoints/<session>/:
--   index.json  turns[n][abs path] = { existed, blob, skip, tool }
--   blobs/      old file contents, named by their sha256
-- The folder goes when the session has no checkpoints left.
local M = {}

local function safe(s) return (tostring(s or "x"):gsub("[^%w%-_.]", "_")) end

local function read_raw(path)
  local st = vim.uv.fs_stat(path)
  if not st or st.type ~= "file" then return nil end
  local f = io.open(path, "rb")
  if not f then return nil end
  local data = f:read("*a")
  f:close()
  return data or ""
end
M.read = read_raw

local function write_raw(path, data)
  vim.fn.mkdir(vim.fs.dirname(path), "p")
  local f = io.open(path, "wb")
  if not f then return false end
  f:write(data or "")
  f:close()
  return true
end

local function display_path(root, abs)
  if root and abs:sub(1, #root + 1) == root .. "/" then return abs:sub(#root + 2) end
  local home = vim.env.HOME
  if home and abs:sub(1, #home + 1) == home .. "/" then return "~/" .. abs:sub(#home + 2) end
  return abs
end

function M.new(cwd)
  cwd = vim.fs.normalize(cwd or vim.fn.getcwd())
  local home = vim.fs.normalize(vim.env.HOME or "")
  local state_dir = (vim.env.XDG_STATE_HOME or (home .. "/.local/state")) .. "/hellion/checkpoints"
  local cp = { root = cwd, ok = true }
  local cache = {} -- sid -> { turns = { [tostring(n)] = { [abs] = rec } } }

  local function dir(sid) return state_dir .. "/" .. safe(sid) end

  -- A path as the agent gave it, made absolute.
  function cp.abs(p)
    if not p or p == "" then return nil end
    if p:sub(1, 2) == "~/" and vim.env.HOME then p = vim.env.HOME .. p:sub(2) end
    if p:sub(1, 1) ~= "/" then p = cwd .. "/" .. p end
    return vim.fs.normalize(p)
  end

  local function load(sid)
    if cache[sid] then return cache[sid] end
    local data
    local raw = read_raw(dir(sid) .. "/index.json")
    if raw then
      local ok, d = pcall(vim.json.decode, raw, { luanil = { object = true, array = true } })
      if ok and type(d) == "table" and type(d.turns) == "table" and not vim.islist(d.turns) then data = d end
    end
    cache[sid] = data or { turns = {} }
    return cache[sid]
  end

  local function save(sid)
    local data = cache[sid]
    if not data then return end
    if next(data.turns) == nil then
      vim.fn.delete(dir(sid), "rf")
      return
    end
    local path = dir(sid) .. "/index.json"
    if write_raw(path .. ".tmp", vim.json.encode(data)) then os.rename(path .. ".tmp", path) end
  end

  -- Kept for the driver's turn hooks; recording happens per tool call.
  function cp.start() end
  function cp.finish() end

  -- One file an edit tool changed in turn n:
  --   { path, tool = tool call id, existed = bool, old_text = string }  exact
  --   { path, tool, skip = "why" }                                       not exact
  -- The first record of a path in a turn is its state before the turn. A
  -- not-exact record is replaced only by an exact one from the same tool call
  -- (the exact information can come in a later update of that call).
  function cp.record(sid, n, e)
    local abs = e and cp.abs(e.path)
    if not (sid and n and abs) then return end
    local data = load(sid)
    local tk = tostring(n)
    data.turns[tk] = data.turns[tk] or {}
    local cur = data.turns[tk][abs]
    if cur and not (cur.skip and not e.skip and cur.tool == e.tool) then return end
    local rec = { tool = e.tool }
    if e.skip then
      rec.skip = e.skip
    else
      rec.existed = e.existed and true or false
      if rec.existed then
        local text = e.old_text or ""
        rec.blob = vim.fn.sha256(text)
        local bp = dir(sid) .. "/blobs/" .. rec.blob
        if not vim.uv.fs_stat(bp) and not write_raw(bp, text) then
          rec = { tool = e.tool, skip = "could not save its old contents" }
        end
      end
    end
    data.turns[tk][abs] = rec
    save(sid)
  end

  -- What rewinding to before message n does to files: each file recorded in
  -- turns n and later goes back to its state before the earliest of them.
  -- Files already in that state are left out; not-exact ones are listed with
  -- action "skip".
  function cp.plan(sid, n)
    if not (sid and n) then return nil, "no session" end
    local data = load(sid)
    local keys = {}
    for tk in pairs(data.turns) do
      local k = tonumber(tk)
      if k and k >= n then keys[#keys + 1] = k end
    end
    table.sort(keys)
    local first = {}
    for _, k in ipairs(keys) do
      for abs, rec in pairs(data.turns[tostring(k)]) do
        if not first[abs] then first[abs] = rec end
      end
    end
    local files = {}
    for abs, rec in pairs(first) do
      local f = { path = display_path(cwd, abs), abs = abs }
      local now = read_raw(abs)
      if rec.skip then
        f.action, f.why = "skip", rec.skip
      elseif not rec.existed then
        if now then f.action = "delete" end
      elseif not (now and vim.fn.sha256(now) == rec.blob) then
        f.action, f.blob = "restore", dir(sid) .. "/blobs/" .. rec.blob
      end
      if f.action then files[#files + 1] = f end
    end
    table.sort(files, function(a, b) return a.path < b.path end)
    return { files = files }
  end

  function cp.restore(sid, n)
    local plan, why = cp.plan(sid, n)
    if not plan then return false, why end
    if #plan.files == 0 then return true, "No code to put back" end
    local restored, deleted, skipped = 0, 0, {}
    for _, f in ipairs(plan.files) do
      if f.action == "delete" then
        if os.remove(f.abs) then deleted = deleted + 1 else skipped[#skipped + 1] = f.path .. " (could not delete)" end
      elseif f.action == "restore" then
        local old = read_raw(f.blob)
        if old and write_raw(f.abs, old) then restored = restored + 1
        else skipped[#skipped + 1] = f.path .. " (could not write)" end
      else
        skipped[#skipped + 1] = f.path .. " (" .. f.why .. ")"
      end
    end
    if restored + deleted > 0 then pcall(vim.cmd, "silent! checktime") end
    local msg = ("Code put back: %d file%s restored, %d removed"):format(
      restored, restored == 1 and "" or "s", deleted)
    if #skipped > 0 then msg = msg .. " · not put back: " .. table.concat(skipped, ", ") end
    return #skipped == 0, msg
  end

  -- The conversation was cut before message n: its checkpoints and later ones go.
  function cp.drop_from(sid, n)
    if not (sid and n) then return end
    local data = load(sid)
    local changed = false
    for tk in pairs(data.turns) do
      local k = tonumber(tk)
      if k and k >= n then data.turns[tk], changed = nil, true end
    end
    if changed then save(sid) end
  end

  return cp
end

return M

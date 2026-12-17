-- What a shell command changed on disk, the same for every agent.
--
-- ACP reports a shell call as a command and its output; when the command
-- edits files (sed -i, a python heredoc, a formatter, git apply) nothing says
-- which, or how. So Hellion looks itself: it keeps what it last saw of the
-- files that may change, and when a shell call ends it compares them with the
-- disk. The files: everything git status lists under the working tree
-- (modified, deleted, untracked); any file the command names, taken under
-- each folder it names or cd's into (and the ones recent calls cd'd into, as
-- the agent's shell stays there); and the files in those folders, when they
-- are outside the git tree, so one made without being named is found too.
--
-- What Hellion last saw is refreshed when a message is sent and when any tool
-- that may write ends, so a shell call is only given what changed while it
-- ran. A file clean in git when the call began was as it is in HEAD. When two
-- shell calls overlap, a change can't be told apart; both are marked.
local M = {}

local MAX_FILE = 1024 * 1024 -- bytes; bigger files are not compared
local MAX_FILES = 2000 -- git status entries; more and only named files count
local MAX_NAMED = 50 -- path-like words taken from a command
local MAX_LISTED = 200 -- files in a folder; more and the folder is not listed
local MAX_RECENT = 4 -- folders the shell was taken to, remembered

local function stamp(st)
  return st.size .. ":" .. st.mtime.sec .. "." .. st.mtime.nsec
end

-- A file as seen now: { stamp, text } (text false: too big, binary or
-- unreadable), or ABSENT.
local ABSENT = { absent = true }
local function look(abs, prev)
  local st = vim.uv.fs_stat(abs)
  if not st or st.type ~= "file" then return ABSENT end
  local s = stamp(st)
  if prev and prev.stamp == s then return prev end
  local text = false
  if st.size <= MAX_FILE then
    local f = io.open(abs, "rb")
    if f then
      text = f:read("*a") or ""
      f:close()
      if text:find("\0", 1, true) then text = false end
    end
  end
  return { stamp = s, text = text }
end

local function text_of(e)
  if e == nil or e.absent then return nil end
  return e.text
end

function M.new(cwd)
  cwd = vim.fs.normalize(cwd or vim.fn.getcwd())
  local w = {}
  local known = {} -- abs -> what was last seen
  local running = {} -- shell calls under way
  -- the git working tree, false when there is none (found now, not when a
  -- message is sent)
  local found = vim.system({ "git", "-C", cwd, "rev-parse", "--show-toplevel" }, { text = true }):wait()
  local root = found.code == 0 and vim.fs.normalize(vim.trim(found.stdout)) or false
  local function git_root() return root end

  local function abs(p)
    if p:sub(1, 2) == "~/" and vim.env.HOME then p = vim.env.HOME .. p:sub(2) end
    if p:sub(1, 1) ~= "/" then p = cwd .. "/" .. p end
    return vim.fs.normalize(p)
  end

  -- what git status lists: changed, deleted and untracked files
  local function dirty()
    local top = git_root()
    if not top then return {} end
    local r = vim.system({ "git", "--no-optional-locks", "-C", top, "status", "--porcelain", "-z",
      "--untracked-files=all", "--no-renames" }, { text = true }):wait()
    if r.code ~= 0 then return {} end
    local out = {}
    for entry in (r.stdout or ""):gmatch("[^%z]+") do
      if #out >= MAX_FILES then return {} end
      local rel = entry:sub(4)
      if rel ~= "" then out[#out + 1] = top .. "/" .. rel end
    end
    return out
  end

  -- the file as HEAD has it, nil when HEAD has no such file
  local function head(p)
    local top = git_root()
    if not top or p:sub(1, #top + 1) ~= top .. "/" then return nil end
    local r = vim.system({ "git", "-C", top, "show", "HEAD:" .. p:sub(#top + 2) }, { text = true }):wait()
    if r.code ~= 0 then return nil end
    local text = r.stdout or ""
    if #text > MAX_FILE or text:find("\0", 1, true) then return false end
    return text
  end

  local function inside_git(p)
    return root and (p == root or p:sub(1, #root + 1) == root .. "/")
  end

  -- Folders the shell was taken to lately: an agent's shell keeps its folder
  -- from one call to the next (Claude's does, inside the project).
  local recent = {}

  -- Where a command may write: the words that look like paths, each as
  -- written when absolute, else under the session folder, under every folder
  -- the command names or cd's into, and under the recent ones (cd /tmp/x &&
  -- sed -i … f.txt). Those folders too, to list: a file made or changed in
  -- one without being named (> "$out", for f in *.txt) is found by listing it.
  local function places(cmd)
    local words, dirs, seen_d = {}, {}, {}
    local function dir(p)
      if p and not seen_d[p] then seen_d[p], dirs[#dirs + 1] = true, p end
    end
    dir(cwd)
    for _, d in ipairs(recent) do dir(d) end
    for target in cmd:gmatch("%f[%w]cd%s+([^%s;&|)]+)") do
      target = target:gsub("^['\"]", ""):gsub("['\"]$", "")
      if target ~= "-" and not target:find("$", 1, true) then dir(abs(target)) end
    end
    for tok in cmd:gmatch("[%w%._%-/~+@]+") do
      if #words >= MAX_NAMED then break end
      if not tok:match("^%-") and (tok:find("/", 1, true) or tok:find("%.[%w_]")) then
        words[#words + 1] = tok
        if tok:match("^[/~]") then
          local p = abs(tok)
          local st = vim.uv.fs_stat(p)
          if not st or st.type == "directory" then dir(p) end -- (or one the command makes)
        end
      end
    end
    local files, seen_f = {}, {}
    local function file(p) if not seen_f[p] then seen_f[p], files[#files + 1] = true, p end end
    for _, tok in ipairs(words) do
      if tok:match("^[/~]") then
        file(abs(tok))
      else
        for _, d in ipairs(dirs) do file(vim.fs.normalize(d .. "/" .. tok)) end
      end
    end
    return files, dirs
  end

  -- The files in a folder (not below it), nil when there are too many to
  -- keep or it is a folder git already watches. An absent folder lists empty.
  local HOME = vim.env.HOME and vim.fs.normalize(vim.env.HOME)
  local function listing(d)
    if inside_git(d) or d == "/" or d == HOME then return nil end
    local st = vim.uv.fs_stat(d)
    if not st then return {} end
    if st.type ~= "directory" then return nil end
    local out = {}
    for name, kind in vim.fs.dir(d) do
      if kind == "file" then
        if #out >= MAX_LISTED then return nil end
        out[#out + 1] = d .. "/" .. name
      end
    end
    return out
  end

  -- What is on disk now becomes what was last seen, given to nobody.
  function w.refresh()
    for _, p in ipairs(dirty()) do known[p] = look(p, known[p]) end
    for p, e in pairs(known) do known[p] = look(p, e) end
  end

  -- A shell call begins. Its command may come later (w.command).
  function w.begin()
    local call = { base = {}, extra = {} }
    for p, e in pairs(known) do call.base[p] = e end
    for other in pairs(running) do other.overlap, call.overlap = true, true end
    running[call] = true
    return call
  end

  -- Where the command may write, as it is now (unless already known). The
  -- command comes while the agent is still writing the call, before it runs.
  function w.command(call, cmd)
    if call.cmd or type(cmd) ~= "string" or cmd == "" then return end
    call.cmd = cmd
    local files, dirs = places(cmd)
    local function keep(p)
      if not call.base[p] and not known[p] and not call.extra[p] then call.extra[p] = look(p) end
    end
    for _, p in ipairs(files) do keep(p) end
    call.dirs = {}
    for _, d in ipairs(dirs) do
      local list = listing(d)
      if list then
        call.dirs[#call.dirs + 1] = d
        for _, p in ipairs(list) do keep(p) end
      end
    end
    for target in cmd:gmatch("%f[%w]cd%s+([^%s;&|)]+)") do
      target = target:gsub("^['\"]", ""):gsub("['\"]$", "")
      local d = abs(target)
      if not inside_git(d) and d ~= cwd and not target:find("$", 1, true) then
        for i = #recent, 1, -1 do if recent[i] == d then table.remove(recent, i) end end
        table.insert(recent, 1, d)
        recent[MAX_RECENT + 1] = nil
      end
    end
  end

  -- The call ended: the files it changed, each { path, old, new } (old nil:
  -- made by it; new nil: deleted), the ones it changed that can't be shown
  -- ({ path, why }), and whether another shell call ran at the same time.
  function w.finish(call)
    running[call] = nil
    local paths, seen = {}, {}
    local function add(p) if not seen[p] then seen[p], paths[#paths + 1] = true, p end end
    for _, p in ipairs(dirty()) do add(p) end
    for p in pairs(known) do add(p) end
    for p in pairs(call.extra) do add(p) end
    -- a file in a listed folder that was not there before is the command's
    for _, d in ipairs(call.dirs or {}) do
      for _, p in ipairs(listing(d) or {}) do add(p) end
    end
    local changes, unshown = {}, {}
    for _, p in ipairs(paths) do
      local before = known[p] ~= nil and known[p] ~= call.base[p] and known[p] -- another tool's, since
        or call.base[p]
      local now = look(p, before or known[p])
      local nowhere = not before and now.absent and call.extra[p] and call.extra[p].absent
      if now ~= before and not nowhere then
        local old
        if before then
          old = text_of(before)
        else
          old = head(p)
          if old == nil then old = text_of(call.extra[p]) end
        end
        local new = text_of(now)
        if old == false or new == false then
          unshown[#unshown + 1] = { path = p, why = "too big or not text" }
        elseif old ~= new then
          changes[#changes + 1] = { path = p, old = old, new = new }
        end
      end
      if not (now.absent and known[p] == nil) then known[p] = now end
    end
    table.sort(changes, function(a, b) return a.path < b.path end)
    return changes, unshown, call.overlap
  end

  -- The turn ended: a call that never said it ended (cancelled) never will.
  function w.settle() running = {} end

  return w
end

return M

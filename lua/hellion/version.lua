-- Single source of truth for client version:
-- 1) BUILD file (stamped by scripts/install.sh)
-- 2) Git HEAD in a dev checkout/worktree ("X.Y.Z" when on tag vX.Y.Z, else "X.Y.Z+<sha7>")
-- 3) BASE fallback
local BASE = "0.3.0"

local function read_line(path)
  local f = io.open(path, "r")
  if not f then return nil end
  local line = f:read("*l")
  f:close()
  return line and line:gsub("^%s+", ""):gsub("%s+$", "") or nil
end

local function resolve_git_dir(root)
  local dot = root .. "/.git"
  local head = read_line(dot .. "/HEAD")
  if head then return dot, dot, head end
  local ptr = read_line(dot)
  local dir = ptr and ptr:match("^gitdir:%s*(.+)$")
  if not dir then return nil end
  if dir:sub(1, 1) ~= "/" then dir = root .. "/" .. dir end
  local commondir = read_line(dir .. "/commondir")
  local common = dir
  if commondir then
    common = commondir:sub(1, 1) == "/" and commondir or (dir .. "/" .. commondir)
  end
  return dir, common, read_line(dir .. "/HEAD")
end

local function read_ref(common, ref)
  local sha = read_line(common .. "/" .. ref)
  if sha and sha:match("^[0-9a-f]+$") then return sha end
  local f = io.open(common .. "/packed-refs", "r")
  if not f then return nil end
  local target
  for line in f:lines() do
    local s, r = line:match("^([0-9a-f]+)%s+(.+)$")
    if r == ref then target = s break end
  end
  f:close()
  return target
end

local function detect()
  local src = debug.getinfo(1, "S").source
  if not src or src:sub(1, 1) ~= "@" then return BASE end
  local root = src:sub(2):match("^(.*)/lua/hellion/version%.lua$")
  if not root then return BASE end
  local stamped = read_line(root .. "/BUILD")
  if stamped and stamped ~= "" then return stamped end
  local _, common, head = resolve_git_dir(root)
  if not head then return BASE end
  local sha = head:match("^ref:%s*(.+)$")
  sha = sha and read_ref(common, sha) or (head:match("^[0-9a-f]+$") and head)
  if not sha then return BASE end
  local tag_sha = read_ref(common, "refs/tags/v" .. BASE)
  if tag_sha == sha then return BASE end
  return BASE .. "+" .. sha:sub(1, 7)
end

return detect()

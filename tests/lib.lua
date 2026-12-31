local root = vim.fs.dirname(vim.fs.dirname(vim.uv.fs_realpath(debug.getinfo(1, "S").source:sub(2))))
package.path = root .. "/lua/?.lua;" .. package.path
local T = { root = root, dir = vim.fn.tempname() }
vim.fn.mkdir(T.dir, "p")

function T.eq(got, want, what)
  if not vim.deep_equal(got, want) then error(("%s\n  got  %s\n  want %s"):format(what or "not equal", vim.inspect(got), vim.inspect(want)), 2) end
end
function T.has(s, part) if not tostring(s):find(part, 1, true) then error(("no %q in:\n%s"):format(part, s), 2) end end

-- A recording made up from screens: { { t, "row", "row", … }, … }, plus other events.
function T.recording(name, screens, events, size)
  local w, h = size and size[1] or 60, size and size[2] or 12
  local lines = { vim.json.encode({ v = 1, started = "2026-01-01T00:00:00", t0 = 0, pid = 1, cwd = "/x", argv = { "nvim" } }) }
  for i, s in ipairs(screens) do
    local e = i == 1 and { { "grid_resize", { 1, w, h } } } or {}
    e[#e + 1] = { "grid_clear", { 1 } }
    for y = 2, #s do
      if s[y] ~= "" then e[#e + 1] = { "grid_line", { 1, y - 2, 0, vim.tbl_map(function(c) return { c, 0 } end, vim.fn.split(s[y], "\\zs")), false } } end
    end
    e[#e + 1] = { "flush", {} }
    lines[#lines + 1] = vim.json.encode({ s = "screen", t = s[1], e = e })
  end
  for _, e in ipairs(events or {}) do lines[#lines + 1] = vim.json.encode(e) end
  local path = T.dir .. "/" .. name .. ".rec"
  vim.fn.writefile(lines, path)
  return path
end

function T.rec(...)
  local r = vim.system({ root .. "/bin/rec", ... }, { text = true }):wait(20000)
  return r.stdout or "", r.code, r.stderr or ""
end

function T.done(cases)
  local bad = 0
  for _, c in ipairs(cases) do
    local ok, err = xpcall(c[2], function(e) return type(e) == "string" and e or vim.inspect(e) end)
    if not ok then bad = bad + 1 end
    io.stdout:write(ok and "ok    " or "FAIL  ", c[1], ok and "\n" or "\n" .. err .. "\n")
  end
  vim.fn.delete(T.dir, "rf")
  os.exit(bad == 0 and 0 or 1)
end
return T

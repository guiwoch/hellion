local root = vim.fs.dirname(vim.fs.dirname(vim.uv.fs_realpath(debug.getinfo(1, "S").source:sub(2))))
package.path = root .. "/lua/?.lua;" .. root .. "/lua/?/init.lua;" .. root .. "/tests/?.lua;" .. package.path
local T = { root = root }
function T.eq(got, want, what)
  if not vim.deep_equal(got, want) then error(("%s\n  got  %s\n  want %s"):format(what or "not equal", vim.inspect(got), vim.inspect(want)), 2) end
end
function T.rng(seed) local x = seed return function(n) x = (x * 1103515245 + 12345) % 2147483648 return math.floor(x / 65536) % n + 1 end end
local words = vim.split("the adapter is started once and then kept so a session that ends early leaves nothing behind while `view.lua` reads from the cache and the painter compares what it wrote with what should be there now — naïve “quotes” and 日本語 appear in some *longer* sentences 👍🏽 over several rows", " ")
vim.list_extend(words, { "**every row**", "[a link](http://x.y)", "a-word-so-long-that-it-has-to-be-cut-somewhere-because-no-row-is-wide-enough-for-it", "2*3", "snake_case" })
function T.words(r, n) local t = {} for i = 1, n do t[i] = words[r(#words)] end return table.concat(t, " ") end
function T.answer(r)
  local t = { T.words(r, 20 + r(40)), "", "## " .. T.words(r, 3), "- " .. T.words(r, 10), "- " .. T.words(r, 25), "  1. " .. T.words(r, 15), "", "```lua" }
  for i = 1, r(10) do t[#t + 1] = ("\tlocal x%d = row(node) + %d"):format(i, i) end
  vim.list_extend(t, { "```", T.words(r, 40), "" })
  return table.concat(t, "\n")
end
function T.diff(r, n) local t = {} for i = 1, n do t[i] = ({ "+", "-", " " })[r(3)] .. "  " .. T.words(r, 5) end return table.concat(t, "\n") end
-- one question, its work with four steps, an answer
function T.turn(out, i, r, open)
  local id = "t" .. i
  local function add(x) out[#out + 1] = x end
  add({ set = id, kind = "quote", band = { "▍ ", "EngineBand" }, text = T.words(r, 5 + r(30)), gap = 1 })
  add({ set = id .. "/w", under = id, kind = "line", guide = { "│", "EngineGuide" }, text = "worked", right = "12s", open = open, gap = 1, keys = { ["<CR>"] = "work" } })
  for k = 1, 4 do
    add({ set = id .. "/w" .. k, under = id .. "/w", indent = 2, kind = "line", guide = { "│", "EngineGuide" }, text = "edit " .. T.words(r, 8), open = open, keys = { d = "detail" } })
    add({ set = id .. "/w" .. k .. "d", under = id .. "/w" .. k, indent = 2, kind = "diff", text = T.diff(r, 5 + r(25)) })
  end
  add({ set = id .. "/a", kind = "markdown", live = true, text = T.answer(r), gap = 1 })
end
-- a random change to what is there; returns the changes
function T.change(r, content, state)
  local c, what = {}, r(15)
  local function pick(f)
    local t = {}
    for id, n in pairs(content.nodes) do if f(n) then t[#t + 1] = id end end
    table.sort(t)
    return t[1] and t[r(#t)]
  end
  local function line(n) return n.kind == "line" end
  if what <= 2 or not next(content.nodes) then state.n = (state.n or 0) + 1 T.turn(c, state.n, r, r(3) == 1)
  elseif what <= 6 then
    local id = pick(function(n) return n.kind == "markdown" end)
    if id then for _ = 1, r(5) do
      local s = T.answer(r)
      local a = r(#s)
      c[#c + 1] = { append = id, text = (s:sub(a, a + r(80)):gsub("[\128-\255]+", "é")) }
    end end
  elseif what <= 9 then local id = pick(line) if id then c[1] = { set = id, open = not content.nodes[id].open } end
  elseif what == 10 then local id = pick(line) if id then c[1] = { set = id, text = T.words(r, r(20)), gap = r(3) - 1 } end
  elseif what == 11 then local id = pick(function(n) return n.depth == 0 end) if id then c[1] = { remove = id } end
  elseif what == 12 then local id = pick(function() return true end) if id then c[1] = { set = id, hidden = not content.nodes[id].hidden } end
  elseif what == 15 then local id = pick(line) if id then c[1] = { set = id, indent = r(5) - 1 } end
  elseif what == 13 then local id = pick(function(n) return n.kind == "markdown" end) if id then c = { { set = id, text = T.answer(r) }, { append = id, text = "and more" } } end
  else
    local id = pick(function(n) return n.depth == 0 end)
    if id then state.k = (state.k or 0) + 1 c[1] = { set = "x" .. state.k, kind = "code", text = T.diff(r, r(6)), before = id } end
  end
  return c, what
end
function T.done(cases)
  local bad = 0
  for _, c in ipairs(cases) do
    local ok, err = xpcall(c[2], function(e) return type(e) == "string" and e or vim.inspect(e) end)
    if not ok then bad = bad + 1 end
    io.stdout:write(ok and "ok    " or "FAIL  ", c[1], ok and "\n" or "\n" .. err .. "\n")
  end
  io.stdout:flush()
  os.exit(bad == 0 and 0 or 1)
end
return T

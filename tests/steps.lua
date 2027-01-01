-- A conversation that grows, folds and changes in small steps must end, at every stop, on the same rows as one
-- drawn at once.   nvim --clean --headless -l tests/steps.lua [SEED]
local root = vim.fn.getcwd()
vim.opt.rtp:prepend(root)
local engine = vim.env.HELLION_ENGINE or (root .. "/engine")
package.path = engine .. "/lua/?.lua;" .. engine .. "/lua/?/init.lua;" .. package.path
local talk, sync, passing, E = require("hellion.ui.conversation"), require("hellion.ui.sync"), require("hellion.ui.passing"), require("engine")
require("hellion.ui.motion").setup("snappy")
local api = vim.api
math.randomseed(tonumber(arg[1]) or 1)
local r = math.random
vim.o.columns, vim.o.lines = 100, 60

local function settle(doc, now) repeat now = now + 16 local a, b = doc:frame(now) until not a and not b return now end
-- the rows, each with the cells before its text
local function rows(buf)
  local out, ns = api.nvim_buf_get_lines(buf, 0, -1, true), api.nvim_create_namespace("engine.margins")
  for _, m in ipairs(api.nvim_buf_get_extmarks(buf, ns, 0, -1, { details = true })) do
    out[m[2] + 1] = #m[4].virt_text[1][1] .. "|" .. out[m[2] + 1]
  end
  return out
end
local function fresh(nodes)
  vim.cmd("enew!")
  local doc = E.new() doc.manual = true
  doc:view({})
  doc:apply(nodes)
  settle(doc, 0)
  return rows(0)
end

local WORDS = { "the", "cache", "**reads**", "`a row`", "twice", "and", "then", "[a link](u)", "nothing", "\n\n", "\n- ", "\n```lua\nreturn 1\n```\n", "日本語" }
local function words(n) local t = {} for i = 1, n do t[i] = WORDS[r(#WORDS)] end return table.concat(t, " ") end

local s = { items = {}, open = {}, closed = {}, label = "claude", model = "Opus", cwd = "/tmp" }
local n, answering = 0, nil
local function add(kind, x) n = n + 1 x.id, x.kind = "i" .. n, kind table.insert(s.items, x) return x end
local function settle_live() if answering then answering.live, answering = nil, nil end end
local STEPS = {
  function() settle_live() add("user", { text = words(8), ts = "10:00" }) end,
  function() settle_live() answering = add("text", { text = words(3), live = true }) end,
  function() settle_live() answering = add("thought", { text = words(3), live = true }) end,
  function() settle_live() add("tool", { name = r(2) == 1 and "Read" or "Bash", hint = words(2), input = { body = "ls | head", lang = "bash" } }) end,
  function() for i = #s.items, 1, -1 do local it = s.items[i] if it.kind == "tool" and not it.output then it.output = { body = words(5), lang = "", error = r(5) == 1 or nil } return end end end,
  function() settle_live() add("queued", { text = words(3), ts = "10:01" }) end,
  function() settle_live() add("pending", { text = words(3) }) end,
  function() for i, it in ipairs(s.items) do if it.kind == "pending" then table.remove(s.items, i) it.kind, it.ts = "user", "10:02" table.insert(s.items, it) return end end end,
  function() settle_live() add("compact", { trigger = "auto", pre = 1000, post = 10, summary = words(4) }) end,
  function() local it = s.items[r(#s.items)] local id = r(2) == 1 and it.id or "work:" .. it.id s.open[id] = not s.open[id] or nil end,
  function() local it = s.items[r(#s.items)] if it.kind == "user" then s.closed[it.id] = not s.closed[it.id] or nil end end,
  function() if r(4) == 1 then table.remove(s.items, r(#s.items)) answering = nil end end,
}

local doc, now = E.new(), 0
doc.manual = true
doc:view({})
local buf, before, refused, sent = api.nvim_get_current_buf(), {}, 0, 0
vim.bo[buf].bufhidden = "hide"
add("user", { text = "start", ts = "9:59" })
local ways, moved = {}, 0
for step = 1, 1500 do
  local act
  if answering and r(4) > 1 then answering.text = answering.text .. " " .. words(1) else
    local k = r(#STEPS)
    STEPS[k]()
    if k == 10 or k == 11 then act = "toggle" end
  end
  if #s.items == 0 then add("user", { text = "again", ts = "9:59" }) end
  while #s.items > 40 do table.remove(s.items, 1) end
  local after = vim.deepcopy(talk.describe(s))
  local changes = passing(sync(before, after), before, after, act)
  for _, c in ipairs(changes) do local h = type(c.how) == "table" and (c.how.change or c.how.rows) or c.how if h then ways[h] = (ways[h] or 0) + 1 end end
  sent = sent + #changes
  for _, x in ipairs(doc:apply(changes) or {}) do refused = refused + 1 print("refused", vim.inspect(x)) end
  before = after
  now = now + 16
  local _, m = doc:frame(now)
  if m then moved = moved + 1 end
  if step % 15 == 0 then
    now = settle(doc, now)
    local got, want = rows(buf), fresh(vim.deepcopy(after))
    api.nvim_win_set_buf(0, buf)
    if not vim.deep_equal(got, want) then
      print(("FAIL after step %d: %d rows, %d at once"):format(step, #got, #want))
      for i = 1, math.max(#got, #want) do if got[i] ~= want[i] then print(i, "steps:", got[i], "\n   once:", want[i]) break end end
      os.exit(1)
    end
  end
end
print(("ok   1500 steps, %.1f changes each, as drawn at once; %d frames moved: %s\n"):format(sent / 1500, moved, vim.inspect(ways):gsub("%s+", " ")))
os.exit(refused == 0 and 0 or 1)

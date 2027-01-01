-- everything below the window: no window, no buffer
local T = dofile(vim.fs.dirname(arg[0]) .. "/lib.lua")
local content, flow, blocks, wrap, md, motion = require("engine.content"), require("engine.flow"), require("engine.blocks"), require("engine.wrap"), require("engine.markdown"), require("engine.motion")
local ALL = 1e12
local function rows(s, w, ...) local L = md.new(w or 60, "") for _, x in ipairs({ s, ... }) do md.feed(L, x) end return vim.list_slice(L.text, 1, L.n), L end
local function follow(f, model) -- the splices, done to a plain list
  local s = f:take()
  for _, x in ipairs(s) do
    local after = vim.list_slice(model, x[2] + 1)
    for i = #model, x[1] + 1, -1 do model[i] = nil end
    vim.list_extend(model, x[3]) vim.list_extend(model, after)
  end
end
local function whole(c, f)
  local g = flow.new(c, f.width)
  assert(g:work(ALL))
  local lines = {}
  follow(g, lines)
  g:close()
  return lines, g
end

T.done({
  { "wrap: nothing too wide, nothing lost", function()
    local r = T.rng(5)
    for _ = 1, 400 do
      local s, w = T.words(r, r(30)), r(70) + 2
      local p, got = wrap.wrap(s, w), {}
      for i = 1, #p, 2 do
        local row = s:sub(p[i], p[i + 1])
        assert(wrap.width(row) <= w, ("%d > %d: %q"):format(wrap.width(row), w, row))
        got[#got + 1] = row
      end
      T.eq((table.concat(got):gsub(" ", "")), (s:gsub(" ", "")))
    end
  end },
  { "a field set to vim.NIL is gone", function()
    local c = content.new()
    c:apply({ { set = "a", kind = "line", text = "x", gap = 1, right = "r" } })
    local f = flow.new(c, 40)
    T.eq(#c:apply({ { set = "a", gap = vim.NIL, right = vim.NIL } }), 0)
    T.eq({ c.nodes.a.data.gap == nil, c.nodes.a.data.right == nil, (whole(c, f)) }, { true, true, { "x" } })
  end },
  { "tabs and control characters are as wide as they are drawn", function()
    T.eq({ wrap.width("a\tb"), wrap.width("\t"), wrap.width("ab"), wrap.width("a\r\27"), wrap.width("\0é") }, { 9, 8, 2, 5, 3 })
  end },
  { "markdown: the parts", function()
    T.eq(rows("one\ntwo\n\n\nthree\n- a\n- b\n\n```lua\nx = 1\n```\n# T\nend\n> q\n\n| a | b |\n|--|--|\n| 1 | *2* |\n"),
      { "one two", "", "three", "• a", "• b", "", "", "x = 1", "", "", "T", "end", "▏ q", "", "a │ b", "──┼──", "1 │ 2" })
  end },
  { "markdown: a text that ends at the closing mark keeps its last line of code", function()
    for _, mark in ipairs({ "```", "~~~" }) do
      for _, lang in ipairs({ "lua", "" }) do
        T.eq(rows(mark .. lang .. "\nx = 1\n" .. mark), { "", "x = 1", "" })
        T.eq(rows(mark .. lang .. "\nx = 1\ny = 2"), { "", "x = 1", "y = 2", "" })
      end
    end
  end },
  { "markdown: a long line of code goes on in the next row, whole or letter by letter", function()
    local long = "local x = " .. ("abcd "):rep(30) .. "-- 日本語 " .. ("y"):rep(90)
    local text = "```lua\n" .. long .. "\nreturn x\n```\nend"
    local whole, L = rows(text)
    local got = {}
    for i = 2, #whole - 4 do got[#got + 1] = i > 2 and whole[i]:gsub("^  ", "") or whole[i] assert(wrap.width(whole[i]) <= 60) end
    T.eq(table.concat(got), long)
    T.eq(whole[#whole - 3], "return x")
    local G = md.new(60, "", {})
    for i = 1, #text do md.feed(G, text:sub(i, i)) end
    T.eq({ G.text, G.spans }, { L.text, L.spans })
  end },
  { "markdown: marks go, colours stay", function()
    local t, L = rows("a **b** `c` *d* [e](u) 2*3 x_y \\*z")
    T.eq(t, { "a b c d e 2*3 x_y *z" })
    T.eq(L.spans[1], { 0, 2, "EngineText", 2, 3, "EngineBold", 3, 4, "EngineText", 4, 5, "EngineCode", 5, 6, "EngineText", 6, 7, "EngineItalic", 7, 8, "EngineText", 8, 9, "EngineLink", 9, 20, "EngineText" })
  end },
  { "markdown: letter by letter ends the same, and rows passed stay", function()
    local r = T.rng(3)
    for k = 1, 8 do
      local s = T.answer(r) .. (k % 2 == 0 and "\n| one | two |\n|---|---|\n| " .. T.words(r, 9) .. " | x |\n\nafter" or "")
      local L, was, done = md.new(70, "  ", { live = true }), {}, 0
      for ch in s:gmatch("[%z\1-\127\194-\244][\128-\191]*") do
        md.feed(L, ch)
        if not L.rows0 then -- (a table's columns move while it comes)
          for i = 1, #was - 2 do if was[i] ~= L.text[i] then error(("row %d of %d: %q -> %q"):format(i, #was, was[i], tostring(L.text[i]))) end end
        end
        assert(L.done >= done) done = L.done
        was = L.rows0 and {} or vim.list_slice(L.text, 1, L.n)
      end
      local M, N = md.new(70, "  ", { live = true }), md.new(70, "  ", {})
      md.feed(M, s) md.feed(N, s)
      T.eq(L.text, M.text) T.eq(L.spans, M.spans) T.eq(L.over, M.over)
      T.eq(N.text, M.text)
    end
  end },
  { "a wrong change is refused, the others count", function()
    local c = content.new()
    local bad = c:apply({ { set = "a", kind = "line", text = "x" }, { set = "b" }, { append = "zz", text = "" }, { append = "a" }, { set = "c", kind = "line", under = "no" }, { set = "d", kind = "line", before = "no" }, { foo = 1 }, { remove = "q" }, { set = "e", kind = "line" } })
    T.eq(#bad, 7) T.eq({ c.nodes.a ~= nil, c.nodes.e ~= nil, c.nodes.d, #c.root.kids }, { true, true, nil, 2 })
  end },
  { "a kind that fails fails in its own place", function()
    blocks.add("bad", function() error("boom") end)
    local n = 0
    blocks.add("later", { new = function() return { text = {}, spans = {}, n = 0, done = 0 } end,
      feed = function(L) n = n + 1 if n > 1 then L.text = {} error("later") end L.text[1], L.n = "fine", 1 return 1 end })
    local c = content.new()
    local f, m = flow.new(c, 50), {}
    c:apply({ { set = "1", kind = "line", text = "before" }, { set = "2", kind = "bad" }, { set = "3", kind = "none" }, { set = "4", kind = "later", text = "" }, { set = "5", kind = "line", text = "after" } })
    f:work(ALL) follow(f, m)
    T.eq({ m[1], m[4], m[5], #m }, { "before", "fine", "after", 5 })
    assert(m[2]:find("can't show bad: .*boom") and m[3]:find("no such kind"), m[2] .. m[3])
    c:apply({ { append = "4", text = "x" } }) c:release(function() return 0 end) follow(f, m)
    assert(m[4]:find("can't show later"), m[4]) T.eq({ m[5], #m }, { "after", 5 })
  end },
  { "line: right side beyond the text, cut with …, leaves when tight", function()
    local function l(w, text) local L = blocks.layout({ kind = "line", indent = 0, data = { right = "12s" } }, text, w) return L.text[1], L.over[1] end
    T.eq({ l(30, "hello") }, { "hello", { 27, "12s", "EngineFaint" } })
    T.eq({ l(20, "日本語日本語日本語") }, { "日本語日本語日…", { 17, "12s", "EngineFaint" } })
    T.eq({ l(8, "hello world") }, { "hello w…" })
  end },
  { "paces: all comes out, in whole letters, faster when more waits", function()
    for name, pace in pairs(motion.paces) do
      local s, out, n = ("naïve 日本語 word "):rep(60), "", 0
      while s ~= "" do
        local k = math.min(#s, pace(s, 16))
        assert(k > 0) out = out .. s:sub(1, k) s = s:sub(k + 1) n = n + 1
        assert(vim.str_utf_start(s .. " ", 1) == 0, name .. " cut a letter")
        assert(n < 200, name .. " too slow")
      end
      T.eq(out, ("naïve 日本語 word "):rep(60))
    end
  end },
  { "text still waiting is part of the text", function()
    local c = content.new()
    c:apply({ { set = "a", kind = "markdown", text = "one", pace = "words" }, { append = "a", text = " two three" } })
    c:release(function() return 4 end)
    T.eq({ content.text(c.nodes.a), content.shown(c.nodes.a) }, { "one two three", "one two" })
  end },
  { "random changes, two widths at once: the rows are those of a layout from nothing", function()
    for seed = (tonumber(arg[1]) or 1), (tonumber(arg[2]) or 12) do
      local r, c, state = T.rng(seed), content.new(), {}
      local fs, ms = { flow.new(c, 90), flow.new(c, 41) }, { {}, {} }
      for step = 1, 60 do
        local ch, what = T.change(r, c, state)
        c:apply(ch)
        c:release(function(_, s) return #s end)
        for i, f in ipairs(fs) do
          f.newest_first = r(2) == 1
          follow(f, ms[i])
          if r(12) == 1 then f:resize(20 + r(90), 0, 30) end
          f:work(r(2) == 1 and 0 or 2e5) -- (0: one node only, the rest stays waiting)
          follow(f, ms[i])
          T.eq(#ms[i], f:total(), ("seed %d step %d kind %d: rows"):format(seed, step, what))
        end
        if step % 5 == 0 then
          for i, f in ipairs(fs) do
            while not f:work(ALL) do end
            follow(f, ms[i])
            local want, g = whole(c, f)
            local where = ("seed %d step %d kind %d"):format(seed, step, what)
            T.eq(ms[i], want, where)
            for n, L in pairs(g.lay) do
              local have = f.lay[n]
              assert(have and have.sum == L.sum, where .. ": sum of " .. n.id)
              for k = 1, L.n do if not vim.deep_equal(L.spans[k], have.spans[k]) then error(where .. ": colours of " .. n.id .. ":" .. k) end end
            end
            for n in pairs(f.lay) do assert(g.lay[n], where .. ": kept for nothing: " .. n.id) end
          end
        end
      end
    end
  end },
})

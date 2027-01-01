-- in a real window (nvim --headless draws too)
local T = dofile(vim.fs.dirname(debug.getinfo(1, "S").source:sub(2)) .. "/lib.lua")
local E = require("engine")
local api, fn = vim.api, vim.fn
vim.o.termguicolors, vim.o.laststatus, vim.o.columns, vim.o.lines = true, 0, 100, 31
local clock = 1000
local function fresh() vim.cmd("silent! only!") vim.cmd("enew") end
local function doc(opts, changes)
  fresh()
  local d = E.new() d.manual, d.now = true, clock
  local v = d:view(opts or {})
  if changes then d:apply(changes) end
  return d, v
end
local function frame(d, ms) clock = clock + (ms or 16) d:frame(clock) vim.cmd.redraw() end
local function all(d) for _ = 1, 500 do clock = clock + 16 local q, m = d:frame(clock) if not q and not m then vim.cmd.redraw() return end end error("never quiet") end
local function screen(v) -- as shown, from the screen itself
  local p, out = api.nvim_win_get_position(v.win), {}
  for y = 1, api.nvim_win_get_height(v.win) do
    local t = {}
    for x = 1, api.nvim_win_get_width(v.win) do t[x] = fn.screenstring(p[1] + y, p[2] + x) end
    out[y] = (table.concat(t):gsub("%s+$", ""))
  end
  return out
end
local function colour(y, x) return fn.synIDattr(fn.screenattr(y, x), "fg#") , fn.screenattr(y, x) end
local function top(v) return fn.getwininfo(v.win)[1].topline end
local function session(n, open) local c, r = {}, T.rng(9) for i = 1, n do T.turn(c, i, r, open) end return c end
local function same(v) -- the buffer is what a flow from nothing says
  local g = require("engine.flow").new(v.content, v.flow.width)
  while not g:work(1e12) do end
  local want = {}
  for _, s in ipairs((g:take())) do for i, l in ipairs(s[3]) do table.insert(want, s[1] + i, l) end end
  g:close()
  if #want == 0 then want = { "" } end
  T.eq(api.nvim_buf_get_lines(v.buf, 0, -1, false), want)
end

T.done({
  { "what goes in is on screen", function()
    local d, v = doc({}, { { set = "a", kind = "line", text = "Hello", right = "now", guide = { "│", "EngineGuide" } }, { set = "b", under = "a", indent = 2, kind = "markdown", text = "some **bold** text" } })
    frame(d)
    local s = screen(v)
    T.eq({ s[1], s[2] }, { "Hello" .. (" "):rep(92) .. "now", "│ some bold text" })
    local plain, bold = fn.screenattr(2, 3), fn.screenattr(2, 8)
    assert(plain ~= bold, "bold looks like the rest")
    assert(fn.screenattr(1, 99) ~= fn.screenattr(1, 1), "the right side isn't faint")
  end },
  { "no cursor gets into the margin, and nothing of it is copied", function()
    local d, v = doc({}, { { set = "a", kind = "line", indent = 2, text = "Hello", guide = { "│", "EngineGuide" } },
      { set = "b", under = "a", indent = 2, kind = "markdown", text = "one\n\n> two\n\nthree", gap = 1 } })
    all(d)
    local function places()
      local at = {}
      for l = 1, api.nvim_buf_line_count(v.buf) do api.nvim_win_set_cursor(v.win, { l, 0 }) at[l] = fn.wincol() end
      return at
    end
    T.eq(places(), { 3, 5, 5, 5, 7, 5, 5 })
    T.eq(api.nvim_buf_get_lines(v.buf, 0, -1, false), { "Hello", " ", "one", " ", "two", " ", "three" })
    d:apply({ { set = "b", indent = 4 }, { set = "c", before = "a", kind = "line", indent = 1, text = "top" } }) all(d)
    T.eq(places(), { 2, 3, 7, 7, 7, 9, 7, 7 })
    d:apply({ { remove = "c" }, { set = "b", indent = 2 } }) all(d)
    T.eq(places(), { 3, 5, 5, 5, 7, 5, 5 })
    T.eq(#api.nvim_buf_get_extmarks(v.buf, api.nvim_create_namespace("engine.margins"), 0, -1, {}), 7)
  end },
  { "taken to the end, the cursor starts afresh: no column from before", function()
    local d, v = doc({ follow = true }, { { set = "a", kind = "line", text = "a long first line" }, { set = "b", kind = "line", text = "another long line" } })
    all(d)
    vim.cmd("normal! gg$")
    d:to_end(v) all(d)
    T.eq(api.nvim_win_get_cursor(v.win), { 2, 0 })
    vim.cmd("normal! k")
    T.eq(api.nvim_win_get_cursor(v.win), { 1, 0 })
    vim.cmd("normal! G$")
    d:apply({ { set = "c", kind = "line", text = "a third long line" } }) all(d)
    T.eq(api.nvim_win_get_cursor(v.win), { 3, 0 })
  end },
  { "empty, filled, emptied, filled", function()
    local d, v = doc({ follow = true })
    frame(d) T.eq(screen(v)[1], "")
    for _ = 1, 2 do
      d:apply({ { set = "a", kind = "line", text = "one" } }) frame(d) T.eq({ screen(v)[1], api.nvim_buf_line_count(v.buf) }, { "one", 1 })
      d:apply({ { remove = "a" } }) frame(d) T.eq(screen(v)[1], "")
    end
  end },
  { "many changes, one frame, one state", function()
    local d, v = doc({ follow = true }, session(3))
    d:apply({ { set = "z", kind = "markdown", text = "a", motion = false }, { append = "z", text = "b" }, { set = "t1/w", open = true }, { set = "z", text = "c" }, { append = "z", text = "d" }, { remove = "t2" } })
    all(d) same(v)
    T.eq(d:text("z"), "cd")
  end },
  { "following with room below: the end stays a quarter of the window above its bottom", function()
    local d, v = doc({ follow = true, free = 0.25 }, session(8)) all(d)
    local function want() return v.flow:total() - 30 + 1 + 7 end
    T.eq(top(v), want())
    d:apply({ { set = "more", kind = "line", text = "x" } }) all(d)
    T.eq(top(v), want())
  end },
  { "following: the end stays in view; not when one looks elsewhere; again when back", function()
    local d, v = doc({ follow = true }, session(8)) all(d)
    T.eq(top(v) + 29, v.flow:total())
    d:apply({ { append = "t8/a", text = ("\n\nmore words"):rep(10) } }) all(d)
    T.eq(top(v) + 29, v.flow:total())
    api.nvim_win_set_cursor(v.win, { 20, 0 }) vim.cmd("normal! zt") vim.cmd.redraw()
    local before = screen(v)
    d:apply({ { append = "t8/a", text = ("\n\nmore words"):rep(10) } }) all(d)
    T.eq(screen(v), before)
    d:to_end(v) all(d)
    T.eq(top(v) + 29, v.flow:total())
  end },
  { "what one reads stays still while things above open, grow and go", function()
    local d, v = doc({}, session(8)) all(d)
    local at = v.flow:row(d.content.nodes["t5/a"]) + 3
    api.nvim_win_set_cursor(v.win, { at, 2 }) vim.cmd("normal! zt") vim.cmd.redraw()
    local before = screen(v)
    for _, c in ipairs({ { set = "t2/w", open = false }, { set = "t2/w", open = true }, { append = "t3/a", text = "\n\nnew\n\nrows" }, { remove = "t1" }, { set = "t4", hidden = true }, { set = "t4", hidden = false }, { set = "new", kind = "code", text = "1\n2\n3", before = "t3" } }) do
      d:apply({ c }) frame(d) T.eq(screen(v), before, vim.inspect(c)) all(d) T.eq(screen(v), before, vim.inspect(c))
    end
    T.eq(api.nvim_win_get_cursor(v.win)[2], 2)
    same(v)
  end },
  { "opening below the cursor moves nothing above", function()
    local d, v = doc({}, session(4)) all(d)
    local row = v.flow:row(d.content.nodes["t2/w"]) + 2
    api.nvim_win_set_cursor(v.win, { row, 0 }) vim.cmd("normal! zz") vim.cmd.redraw()
    local before = vim.list_slice(screen(v), 1, 15)
    d:apply({ { set = "t2/w", open = false } }) frame(d) T.eq(vim.list_slice(screen(v), 1, 15), before)
    d:apply({ { set = "t2/w", open = true } }) frame(d) T.eq(vim.list_slice(screen(v), 1, 15), before)
  end },
  { "reveal, also of what isn't laid out yet", function()
    local d, v = doc({ follow = true })
    d:apply(session(60, true)) d:reveal(v, "t30/a", "centre") all(d)
    T.eq(v:node().id, "t30/a") T.eq(fn.line(".") - top(v), 15)
    same(v)
  end },
  { "two windows, two widths, one content", function()
    local d, v = doc({ follow = true }, session(5)) all(d)
    vim.cmd("vsplit | enew") api.nvim_win_set_width(0, 36)
    local w = d:view({}) all(d)
    d:apply({ { append = "t5/a", text = "\n\nseen in both" }, { set = "t1/w", open = true } }) all(d)
    same(v) same(w)
    assert(v.flow.width > w.flow.width and v.flow:total() < w.flow:total())
    T.eq(top(w), 1)
    api.nvim_win_close(w.win, true) frame(d)
    T.eq({ #d.views, #d.content.listeners }, { 1, 1 })
    all(d) same(v)
  end },
  { "another width: right at once where one looks, the reader's place kept", function()
    local d, v = doc({}, session(30, true)) all(d)
    d:reveal(v, "t20/a") all(d)
    vim.cmd("vsplit | wincmd p") api.nvim_win_set_width(v.win, 50) frame(d)
    T.eq(v.flow:at(top(v) - 1).id, "t20/a")
    v.flow:each(top(v) - 1, top(v) + 29, function(n) T.eq(v.flow:laid(n).w, 50) end)
    all(d) same(v)
    T.eq(v.flow:at(top(v) - 1).id, "t20/a")
  end },
  { "new text fades in, then is plain; paced text all comes", function()
    local d = doc({ follow = true }, { { set = "a", kind = "markdown", text = "old", pace = "words" } }) frame(d)
    local plain = fn.screenattr(1, 1)
    d:apply({ { append = "a", text = " new words come one after the other" } }) frame(d)
    assert(fn.screenstring(1, 5) == "n" and fn.screenattr(1, 5) ~= plain, "not fading")
    T.eq(fn.screenattr(1, 1), plain, "the old text fades too")
    assert(fn.screenstring(1, 38) == " ", "all at once")
    T.eq(d:text("a"), "old new words come one after the other")
    all(d) frame(d, 500)
    T.eq({ fn.screenstring(1, 38), fn.screenattr(1, 5) }, { "r", plain })
  end },
  { "keys: told by node, the closest one that knows the key; others do what they always do", function()
    local got = {}
    local d, v = doc({ keys = { q = "close" }, on = function(e) got[#got + 1] = e.action .. " " .. tostring(e.node) end }, session(1, true)) all(d)
    local function at(id, k) api.nvim_win_set_cursor(v.win, { v.flow:row(d.content.nodes[id]) + 1 + (d.content.nodes[id].data.gap or 0), 0 }) api.nvim_feedkeys(vim.keycode(k), "x", false) end
    at("t1/w2d", "d") at("t1/w2d", "<CR>") at("t1/w", "<CR>") at("t1/a", "q")
    T.eq(got, { "detail t1/w2", "work t1/w", "work t1/w", "close t1/a" })
    T.eq(#got, 4)
  end },
  { "the window's own numbers stay, and rows fit beside them", function()
    fresh()
    vim.wo.number, vim.wo.relativenumber, vim.wo.cursorline = true, true, true
    local d = E.new() d.manual, d.now = true, clock
    local v = d:view({}) d:apply(session(12, true)) all(d) frame(d)
    T.eq({ vim.wo.number, vim.wo.relativenumber, vim.wo.cursorline }, { true, true, true })
    T.eq(v.flow.width, 100 - fn.getwininfo(v.win)[1].textoff)
    assert(v.flow.width < 100)
    all(d) same(v)
    vim.wo.number, vim.wo.relativenumber, vim.wo.cursorline = false, false, false
  end },
  { "nothing can write in it, and nothing global is changed", function()
    local before = { vim.go.scrolloff, vim.go.wrap, vim.go.list }
    local _, v = doc({}, session(1))
    T.eq(vim.bo[v.buf].modifiable, false)
    vim.cmd("enew") T.eq({ vim.go.scrolloff, vim.go.wrap, vim.go.list }, before)
  end },
  { "random changes in a window: still, right, and without an error", function()
    vim.v.errmsg = ""
    for seed = 1, 10 do
      local r, state = T.rng(seed + 100), {}
      local d, v = doc({ follow = seed % 2 == 0 })
      for step = 1, 40 do
        if v.flow:total() > 0 and r(3) == 1 then
          api.nvim_win_set_cursor(v.win, { r(v.flow:total()), 0 }) vim.cmd("normal! " .. ({ "zt", "zz", "zb" })[r(3)]) vim.cmd.redraw()
        end
        local follow = v.follow and fn.line(".") >= v.flow:total()
        local n, i = v.flow:at(top(v) - 1)
        local ch, what = T.change(r, d.content, state)
        d:apply(ch) frame(d)
        local L = n and not n.gone and v.flow:laid(n)
        if follow then T.eq(top(v), math.max(1, v.flow:total() - 29), ("seed %d step %d kind %d: end"):format(seed, step, what))
        elseif L and i >= 1 and i <= L.n then
          local m, k = v.flow:at(top(v) - 1)
          T.eq({ m.id, k }, { n.id, i }, ("seed %d step %d kind %d: moved"):format(seed, step, what))
        end
      end
      all(d) same(v)
    end
    T.eq(vim.v.errmsg, "")
  end },
  { "by itself: the first change at once, then no more than a frame per tick, then rest", function()
    local d = doc({ follow = true }) d.manual = false
    local n, f = 0, d.frame
    d.frame = function(...) n = n + 1 return f(...) end
    vim.wait(100) n = 0
    local t = vim.uv.hrtime()
    d:apply({ { set = "a", kind = "markdown", text = "", motion = false } })
    vim.wait(100, function() return n > 0 end, 1)
    assert((vim.uv.hrtime() - t) / 1e6 < 12, "late")
    for i = 1, 100 do d:apply({ { append = "a", text = "word " .. i .. " " } }) vim.wait(1) end
    assert(n <= 20, n .. " frames")
    vim.wait(100) n = 0 vim.wait(150)
    T.eq(n, 0, "frames while nothing happens")
  end },
})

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
  { "a block rolls open and shut: the rows one after the other, nothing above moves, one can turn back halfway", function()
    local d, v = doc({}, session(4)) all(d)
    local row = v.flow:row(d.content.nodes["t2/w"]) + 2
    api.nvim_win_set_cursor(v.win, { row, 0 }) vim.cmd("normal! zz") vim.cmd.redraw()
    local before, rows = vim.list_slice(screen(v), 1, 15), {}
    local function go(open) d:apply({ { set = "t2/w", open = open } }, "roll") end
    local function still() T.eq(vim.list_slice(screen(v), 1, 15), before) T.eq(api.nvim_win_get_cursor(v.win)[1], row) end
    local full, shut
    all(d) go(false) all(d) still() shut = v:total() go(true) all(d) still() full = v:total() same(v)
    go(false)
    for i = 1, 6 do frame(d, 16) rows[i] = v:total() still() end
    for i = 2, 6 do assert(rows[i] < rows[i - 1] and rows[i] > shut, vim.inspect(rows)) end
    go(true) frame(d, 1) assert(v:total() >= rows[6]) frame(d) assert(v:total() > rows[6] and v:total() < full, "no way back") still()
    all(d) T.eq(v:total(), full) same(v)
  end },
  { "a swap: the old darkens where it is, then the new brightens; the height changes once, while all is dark", function()
    local d, v = doc({}, { { set = "h", kind = "line", text = "head" }, { set = "a", under = "h", kind = "markdown", text = "old one\n\nold two" }, { set = "z", kind = "line", text = "after" } })
    all(d)
    local plain, page = colour(2, 1), api.nvim_get_hl(0, { name = "Normal" }).bg
    d:apply({ { set = "a", hidden = true }, { set = "b", under = "h", kind = "markdown", text = "new" } }, "swap")
    local seen, last = {}, nil
    for _ = 1, 45 do
      frame(d)
      local s, c = screen(v), colour(2, 1)
      if s[2] ~= last then seen[#seen + 1] = s[2] last = s[2] end
      T.eq(s[1], "head")
      if s[2] == "old one" then T.eq(s[5], "after") else T.eq(s[3], "after") end
      if s[2] == "new" and #seen == 2 and not seen.c then seen.c = c assert(c ~= plain, "bright at once") end
    end
    seen.c = nil
    T.eq(seen, { "old one", "new" })
    T.eq({ colour(2, 1), page == nil }, { plain, page == nil })
    all(d) same(v)
  end },
  { "following, the end stays in view at every moment of a move", function()
    local d, v = doc({ follow = true }, session(6)) all(d)
    for _, how in ipairs({ "roll", "swap", "join", "come" }) do
      for _, c in ipairs({ { set = "t6/w", hidden = true }, { set = "t6/w", hidden = false }, { set = "n" .. how, kind = "code", text = "1\n2\n3" } }) do
        d:apply({ c }, how)
        for _ = 1, 50 do frame(d) T.eq(top(v) + 29, v:total(), how) end
        same(v)
      end
    end
  end },
  { "what changes its colour shows it once; what beats does so until it is gone; with motion off all stands", function()
    local m = require("engine.motion")
    m.tints.done = { ms = 200, at = function() return "Search" end }
    m.beats.dot = { at = function(now) return now % 200 < 100 and "EngineAdded" or "EngineRemoved" end }
    m.beats.clock = { always = true, at = function(now, _, from) return nil, math.floor((now - from) / 1000) .. "s" end }
    local function line(hl, beat) return { set = "a", kind = "line", parts = { { "x", hl, beat = beat }, { " name", "EngineText" } }, right = { { "  ", { "clock", clock, rest = "EngineFaint" } } } } end
    local d, v = doc({}, { line("EngineFaint", { "dot" }) })
    frame(d) local a, b = fn.screenattr(1, 1), {}
    for _ = 1, 20 do frame(d) b[fn.screenattr(1, 1)] = true end
    T.eq(vim.tbl_count(b), 2) assert(b[a])
    frame(d, 2000) T.eq(screen(v)[1]:sub(-2), "2s")
    d:apply({ vim.tbl_extend("force", line("EngineAdded"), { how = { change = "done" }, right = vim.NIL }) }) frame(d)
    local lit, rest = fn.screenattr(1, 1), fn.screenattr(1, 4)
    all(d) assert(fn.screenattr(1, 1) ~= lit and fn.screenattr(1, 4) == rest, "no flash")
    m.on = false
    d:apply({ line("EngineFaint", { "dot" }), { set = "b", kind = "line", text = "b" } }, "come") frame(d)
    T.eq(screen(v)[2], "b") a = fn.screenattr(1, 1)
    frame(d, 100) T.eq(fn.screenattr(1, 1), a)
    m.beats.clock.always = nil d:apply({ { set = "b", text = "c" } }) frame(d)
    clock = clock + 16 local _, more = d:frame(clock) assert(not more, "nothing moves, and yet it draws on")
    d:apply({ { set = "b", kind = "line", light = true, parts = { { "said, no text", "EngineText" } } } }) frame(d)
    T.eq({ screen(v)[2], api.nvim_buf_get_lines(v.buf, 1, 2, true)[1]:find("said") }, { "said, no text" })
    m.on, m.tints.done, m.beats.dot, m.beats.clock = true, nil, nil, nil
  end },
  { "what is copied: a line of many rows is one, empty rows are empty, signs in the margin are not there", function()
    local long = "one two three four five six seven eight nine ten eleven twelve"
    local code = "local a_rather_long_name = another_long_name(with, some, arguments)"
    local d, v = doc({}, { { set = "h", kind = "line", text = "head", guide = { "│", "EngineGuide" }, indent = 2 },
      { set = "a", under = "h", indent = 2, kind = "markdown", margin = 60, text = long .. "\n\n- " .. long .. "\n\n> " .. long .. "\n\n```\n" .. code .. "\n```\nend" },
      { set = "t", kind = "text", margin = 60, hang = 2, indent = 2, parts = { { "x ", "EngineBold" }, { long, "EngineText" } } } })
    all(d)
    vim.cmd('normal! ggVG"ay')
    T.eq(fn.getreg("a", 1, true), { "head", long, "", "- " .. long, "", long, "", code, "", "end", "x " .. long })
    vim.cmd('normal! 2Gwvj0"by') -- (from within a row to within the next)
    T.eq(fn.getreg("b", 1, true), { long:sub(5, (api.nvim_buf_get_lines(v.buf, 1, 2, true)[1]):len() + 2) })
    vim.cmd('normal! 2Gyy') T.eq(fn.getreg('"'), api.nvim_buf_get_lines(v.buf, 1, 2, true)[1] .. "\n")
  end },
  { "{ and } stop at empty rows, though those hold a space", function()
    local d = doc({}, { { set = "a", indent = 2, kind = "markdown", text = "one\n\ntwo\n- x\n\nthree" } }) all(d)
    local at = {}
    for i, k in ipairs({ "}", "}", "}", "{", "{", "{", "2}" }) do api.nvim_feedkeys(k, "x", false) at[i] = fn.line(".") end
    T.eq(at, { 2, 5, 6, 5, 2, 1, 5 })
    vim.cmd("normal! gg") api.nvim_feedkeys('"cy}', "x", false)
    T.eq(fn.getreg("c", 1, true), { "one" })
  end },
  { "levels: out to what one is in, its line lit, and back to where it began; leaving it ends it", function()
    local cursor = vim.o.guicursor
    local d, v = doc({}, { { set = "w", kind = "line", text = "work", guide = { "│", "EngineGuide" } }, { set = "c", under = "w", indent = 2, kind = "line", text = "call", guide = { "┊", "EngineGuide" } },
      { set = "o", under = "c", indent = 2, kind = "code", text = "1\n2\n3" }, { set = "z", kind = "line", text = "after" } }) all(d)
    local function at(l, c) api.nvim_win_set_cursor(v.win, { l, c }) api.nvim_exec_autocmds("CursorMoved", { buffer = v.buf }) vim.cmd.redraw() end
    at(4, 0) local plain = { fn.screenattr(4, 1), fn.screenattr(4, 3) }
    assert(d:out(v)) vim.cmd.redraw()
    T.eq(v:node().id, "c") assert(vim.o.guicursor ~= cursor, "two cursors")
    assert(fn.screenattr(4, 3) ~= plain[2] and fn.screenattr(3, 3) ~= plain[2] and fn.screenattr(4, 3) ~= fn.screenattr(3, 3)) T.eq(fn.screenattr(4, 1), plain[1])
    at(5, 0) T.eq(v:node().id, "c")
    assert(d:out(v)) vim.cmd.redraw() T.eq(v:node().id, "w") assert(fn.screenattr(5, 1) ~= plain[1]) T.eq(fn.screenattr(3, 3), plain[2])
    d:apply({ { set = "c", open = false } }, "roll") all(d)
    T.eq(v:node().id, "w")
    T.eq(d:back(v), {}) T.eq(v:node().id, "c")
    T.eq(d:back(v), { "c" }) d:apply({ { set = "c", open = true } }) all(d)
    T.eq(api.nvim_win_get_cursor(v.win), { 4, 0 }) T.eq({ v:node().id, vim.o.guicursor }, { "o", cursor })
    T.eq(d:back(v), false)
    at(4, 0) d:out(v) at(6, 0) T.eq({ v:node().id, vim.o.guicursor }, { "z", cursor })
    at(1, 0) T.eq(d:out(v), false) at(3, 0) at(4, 0) d:out(v) vim.cmd("vsplit | enew") T.eq(vim.o.guicursor, cursor)
  end },
  { "steps from one thing to the next of its sort", function()
    local d, v = doc({}, {}) local c = session(3, true) for _, x in ipairs(c) do if x.kind == "quote" then x.stop = "q" end end
    d:apply(c) all(d)
    local function go(by) local ok = d:step(v, by, "q") all(d) return ok and v:node().id end
    api.nvim_win_set_cursor(v.win, { 2, 0 })
    T.eq({ go(1), go(1), go(1) }, { "t2", "t3", false })
    local w = fn.line(".") T.eq(w, v:row_of(d.content.nodes.t3)) assert(w >= top(v) and w < top(v) + 30)
    T.eq({ go(-1), go(-1), go(-1) }, { "t2", "t1", false })
    vim.cmd("normal! G") T.eq(go(-1), "t3")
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
  { "going to a row of a node: where it is, what its kind says of it, and its end in sight", function()
    E.blocks.add("marked", function() return { "a", "b", "c", "d" }, {}, nil, nil, nil, { [2] = "two" } end)
    local d, v = doc({}, session(12, true)) all(d)
    d:apply({ { set = "m", kind = "marked" } }) d:reveal(v, "t1/a") all(d)
    d:go(v, "m", 2, true) all(d)
    T.eq({ d:at(v) }, { "m", "two" })
    T.eq(top(v) + 29, v:total()) same(v)
    d:go(v, "m") all(d) T.eq({ d:at(v) }, { "m" })
  end },
  { "keys: taken away from a node, the window goes on", function()
    vim.v.errmsg = ""
    local d, v = doc({}, { { set = "a", kind = "text", text = "one", keys = { q = "close" } } }) all(d)
    d:apply({ { set = "a", text = "two", keys = vim.NIL } }) all(d)
    same(v)
    T.eq(d.content.nodes.a.data.keys, nil)
  end },
  { "the numbers get wider: rows are laid out for what is left, with nobody asking", function()
    fresh()
    vim.wo.number, vim.wo.numberwidth, vim.wo.signcolumn = true, 1, "no"
    local d = E.new() local v = d:view({})
    for i = 1, 9 do d:apply({ { set = "r" .. i, kind = "text", text = "row" } }) end
    vim.wait(60) vim.cmd.redraw() vim.wait(60)
    local w = v.flow.width
    d:apply({ { set = "r10", kind = "text", text = "row" } })
    vim.wait(60) vim.cmd.redraw() vim.wait(60)
    T.eq(v.flow.width, w - 1)
    vim.wo.number, vim.wo.numberwidth = false, 4
  end },
  { "random changes in a window: still, right, and without an error", function()
    vim.v.errmsg = ""
    for seed = 1, 10 do
      local r, state = T.rng(seed + 100), {}
      local d, v = doc({ follow = seed % 2 == 0 })
      for step = 1, 40 do
        if v:total() > 0 and r(3) == 1 then
          api.nvim_win_set_cursor(v.win, { r(v:total()), 0 }) vim.cmd("normal! " .. ({ "zt", "zz", "zb" })[r(3)]) vim.cmd.redraw()
        end
        local follow = v.follow and fn.line(".") >= v:total()
        local n, i = v.flow:at(v.gate:to_flow(top(v) - 1))
        local ch, what = T.change(r, d.content, state)
        d:apply(ch, seed > 5 and ({ "roll", "swap", "join", "come" })[r(5)] or nil) frame(d)
        if seed > 5 and r(2) == 1 then for _ = 1, 40 do frame(d) end end
        local L = n and not n.gone and v.flow:laid(n)
        if follow then T.eq(top(v), math.max(1, v:total() - 29), ("seed %d step %d kind %d: end"):format(seed, step, what))
        elseif L and i >= 1 and i <= L.n then
          local m, k = v.flow:at(v.gate:to_flow(top(v) - 1))
          T.eq({ m.id, k }, { n.id, i }, ("seed %d step %d kind %d: moved"):format(seed, step, what))
        end
      end
      all(d) same(v)
    end
    T.eq(vim.v.errmsg, "")
  end },
  { "the same with rows kept between the cursor and the edge", function()
    vim.v.errmsg = ""
    vim.go.scrolloff = 4
    for seed = 11, 16 do
      local r, state = T.rng(seed + 100), {}
      local d, v = doc({ follow = seed % 2 == 0 })
      for step = 1, 40 do
        if v:total() > 0 and r(3) == 1 then
          api.nvim_win_set_cursor(v.win, { r(v:total()), 0 }) vim.cmd("normal! " .. ({ "zt", "zz", "zb" })[r(3)]) vim.cmd.redraw()
        end
        local follow = v.follow and fn.line(".") >= v:total()
        local n, i = v.flow:at(v.gate:to_flow(top(v) - 1))
        local ch, what = T.change(r, d.content, state)
        d:apply(ch, seed > 5 and ({ "roll", "swap", "join", "come" })[r(5)] or nil) frame(d)
        if seed > 5 and r(2) == 1 then for _ = 1, 40 do frame(d) end end
        local L = n and not n.gone and v.flow:laid(n)
        if follow then T.eq(top(v), math.max(1, v:total() - 29), ("seed %d step %d kind %d: end"):format(seed, step, what))
        elseif L and i >= 1 and i <= L.n then
          local m, k = v.flow:at(v.gate:to_flow(top(v) - 1))
          T.eq({ m.id, k }, { n.id, i }, ("seed %d step %d kind %d: moved"):format(seed, step, what))
        end
      end
      all(d) same(v)
    end
    vim.go.scrolloff = 0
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

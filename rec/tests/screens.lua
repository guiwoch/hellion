-- the screen rebuilt, and compared
local T = dofile(vim.fs.dirname(arg[0]) .. "/lib.lua")
local grid, compare, load = require("rec.grid"), require("rec.compare"), require("rec.load")
local function cells(s, id) return vim.tbl_map(function(c) return { c, id or 0 } end, vim.fn.split(s, "\\zs")) end
local function screen(...) local l, n = {}, select("#", ...) for i = 1, n do l[i - 1] = (select(i, ...)) end return { lines = l, w = 60, h = n } end
local function filled(h)
  local g = grid.new()
  g.apply({ "grid_resize", { 1, 10, h } })
  for y = 0, h - 1 do g.apply({ "grid_line", { 1, y, 0, cells("row " .. y), false } }) end
  return g
end

T.done({
  { "a cell repeated, and the colour carried along", function()
    local g = filled(1)
    g.apply({ "grid_line", { 1, 0, 0, { { "a", 7, 3 }, { "b" }, { " ", 0, 6 } }, false } })
    T.eq(g.row(0), "aaab")
    local _, a = g.cells(0)
    T.eq({ a[1], a[3], a[4], a[5] }, { 7, 7, 7, 0 })
  end },
  { "a wide character takes two cells", function()
    local g = filled(1)
    g.apply({ "grid_line", { 1, 0, 0, { { "日" }, { "" }, { "x" }, { " ", 0, 7 } }, false } })
    T.eq(g.row(0), "日x")
  end },
  { "scrolling up and down, within a region", function()
    local g = filled(6)
    g.apply({ "grid_scroll", { 1, 1, 5, 0, 10, 2, 0 } })
    T.eq({ g.row(0), g.row(1), g.row(2), g.row(5) }, { "row 0", "row 3", "row 4", "row 5" })
    g = filled(6)
    g.apply({ "grid_scroll", { 1, 1, 5, 0, 10, -2, 0 } })
    T.eq({ g.row(0), g.row(3), g.row(4), g.row(5) }, { "row 0", "row 1", "row 2", "row 5" })
  end },
  { "a smaller, then larger screen keeps what is left", function()
    local g = filled(4)
    g.apply({ "grid_resize", { 1, 3, 2 } })
    g.apply({ "grid_resize", { 1, 10, 4 } })
    T.eq({ g.row(0), g.row(1), g.row(2) }, { "row", "row", "" })
  end },
  { "movement is told as movement", function()
    local a = screen("first line", "second line", "third line", "fourth line", "", "")
    local b = screen("", "first line", "second line", "third line", "fourth line", "")
    local d = compare.diff(a, b)
    T.eq({ #d.moves, d.moves[1].by, d.moves[1].first, d.moves[1].last, #d.rows }, { 1, 1, 0, 3, 0 })
  end },
  { "new, gone and changed rows", function()
    local d = compare.diff(screen("stays here", "old text", "leaves now", ""), screen("stays here", "new text", "", "arrives now"))
    T.eq(vim.tbl_map(function(r) return r.kind .. r.y end, d.rows), { "changed1", "gone2", "new3" })
    T.eq(#d.moves, 0)
  end },
  { "equal rows in a block move with the block", function()
    local d = compare.diff(screen("the header", "same same", "the middle", "same same", "", ""), screen("", "", "the header", "same same", "the middle", "same same"))
    T.eq({ #d.moves, d.moves[1].by, d.moves[1].rows }, { 1, 2, 4 })
  end },
  { "a killed recorder's half line is left out", function()
    local p = T.recording("half", { { 0, "hello there" } })
    local f = io.open(p, "a") f:write('{"s":"screen","t":5,"e":[["gri') f:close()
    local r = load.read(p)
    T.eq({ #r.frames, r.bad, r.frames[1].lines[0] }, { 1, 1, "hello there" })
  end },
  { "not a recording, and a newer one, are said", function()
    vim.fn.writefile({ "hello" }, T.dir .. "/x")
    vim.fn.writefile({ '{"v":99}' }, T.dir .. "/y")
    T.has(select(2, load.read(T.dir .. "/x")), "not a recording")
    T.has(select(2, load.read(T.dir .. "/y")), "newer rec")
  end },
})

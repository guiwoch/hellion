-- A shell call that changed files is drawn as "Edit via Bash": the files in
-- its hint, +N -M, the diff below, counted with the edits, and rewind can put
-- the files back. A shell call that changed nothing stays a Bash row.
local root = vim.env.HELLION_ROOT
local T = dofile(root .. "/tests/lib.lua")
local S = T.start_hellion(root)

local tw, tb = T.win("Hellion transcript")
local cw, cb = T.win("Hellion compose")
T.assert(tw and tb and cw and cb, "windows not ready")
T.wait(5000, function() return S.acp and S.acp.session_id ~= nil end, "acp session_id")

local function write(name, text)
  local f = assert(io.open(S.cwd .. "/" .. name, "w"))
  f:write(text)
  f:close()
end
write("b.txt", "one\ntwo\nthree\n")

local function send(text, done)
  vim.api.nvim_buf_set_lines(cb, 0, -1, false, { text })
  S.send()
  T.wait(5000, function() return S.effective() == "idle" and T.find_line(tb, done) ~= nil end, text)
end
local function tool(id)
  for _, it in ipairs(S.items) do
    if it.kind == "tool" and it.id == id then return it end
  end
end
local function open_all()
  for _, it in ipairs(S.items) do if it.kind == "tool" then S.open_tools[it.id] = true end end
  for l = 1, vim.api.nvim_buf_line_count(tb) do
    local m = S.marks[l]
    if m and m.kind == "work" then S.work_open[m.turn.id] = true end
  end
  S.redraw()
end

-- a command that only reads stays Bash
send("shell read", "Edited a.txt (turn 1)")
local r = tool("t1-read")
T.assert(r and r.name == "Bash" and not r.via and not r.diff, "a read-only command should stay Bash: " .. vim.inspect(r and { r.name, r.via }))
T.pass("a shell call that changed nothing stays a Bash row")

-- a python heredoc that rewrites b.txt (named in the command, no git here)
send("shell edit", "Edited a.txt (turn 2)")
local e = tool("t2-edit")
T.assert(e and e.name == "Edit" and e.via == "Bash", "the edit should read Edit via Bash: " .. vim.inspect(e and { e.name, e.via }))
T.assert(e.add == 1 and e.rm == 1, ("+1 -1 expected, got +%s -%s"):format(e.add, e.rm))
T.assert(e.hint:match("^b%.txt · "), "the hint should name b.txt first: " .. e.hint)
T.assert(not e.hint:find("a.txt", 1, true), "a.txt was the edit tool's, not the command's: " .. e.hint)
open_all()
local txt = T.text(tb)
T.assert(txt:find("⏺ Edit via Bash", 1, true), "no Edit via Bash row:\n" .. txt)
T.assert(txt:find("+1 -1", 1, true), "no +1 -1 on the row:\n" .. txt)
T.assert(txt:find("- two", 1, true) and txt:find("+ TWO", 1, true), "no diff rows:\n" .. txt)
T.pass("a shell call that edited a named file reads Edit via Bash, with its diff")

-- counted with the edits on the folded work row
S.work_open = {}
S.redraw()
local works = {}
for l = 1, vim.api.nvim_buf_line_count(tb) do
  local m = S.marks[l]
  if m and m.kind == "work" then works[#works + 1] = vim.api.nvim_buf_get_lines(tb, l - 1, l, false)[1] end
end
local work = works[2] or "" -- (the fake's second turn also edits a.txt, c.txt and d.txt)
T.assert(work:find("Edit 4", 1, true) and not work:find("Bash", 1, true),
  "the second turn's work row should count four edits and no Bash: " .. vim.inspect(works))
T.pass("counted with the edits")

-- rewind knows the old b.txt
local plan = S.checkpoints.plan(S.acp.session_id, 2)
local found
for _, f in ipairs(plan.files) do if f.path == "b.txt" then found = f end end
T.assert(found and found.action == "restore", "rewind should put b.txt back: " .. vim.inspect(plan))
T.pass("rewind puts a shell call's edit back")

-- cd'd into a folder outside the work folder (one the command makes), a file
-- named only relative to it: made, then its odd lines removed
send("shell make", "Edited a.txt (turn 3)")
local mk = tool("t3-make")
T.assert(mk and mk.via == "Bash" and mk.add == 4 and mk.rm == 0 and mk.hint:match("^n%.txt · "),
  "making n.txt in ../outside should read Edit via Bash +4 -0: " .. vim.inspect(mk and { mk.name, mk.add, mk.rm, mk.hint }))
send("shell odd", "Edited a.txt (turn 4)")
local odd = tool("t4-odd")
T.assert(odd and odd.via == "Bash" and odd.add == 0 and odd.rm == 2,
  "removing the odd lines should read Edit via Bash +0 -2: " .. vim.inspect(odd and { odd.name, odd.add, odd.rm, odd.hint }))
T.pass("a shell call that cd's elsewhere and edits a file named relative to it is found")

-- the agent's shell stays where a call cd'd: a later call names the file bare
local W = S.shell_edits
local outside = vim.fs.normalize(S.cwd .. "/../outside")
local c = W.begin()
W.command(c, "sed -i 's/2/two/' n.txt")
vim.system({ "sh", "-c", "sed -i 's/2/two/' n.txt" }, { cwd = outside }):wait()
local ch = W.finish(c)
T.assert(#ch == 1 and ch[1].path == outside .. "/n.txt" and ch[1].new == "two\n4\n",
  "a bare name should be found in the folder a recent call cd'd into: " .. vim.inspect(ch))
T.pass("a bare name is found where the shell stayed")

-- in a git working tree, a file the command never names is found too
local function sh(cmd)
  local r2 = vim.system({ "sh", "-c", cmd }, { cwd = S.cwd, text = true }):wait()
  T.assert(r2.code == 0, cmd .. ": " .. (r2.stderr or ""))
end
write("tracked.txt", "alpha\nbeta\n")
write("change.sh", "printf 'alpha\\nbeta\\ngamma\\n' > tracked.txt\n")
sh("git init -q && git add tracked.txt change.sh && git -c user.name=t -c user.email=t@t commit -qm init")
S.shell_edits = require("hellion.shell_edits").new(S.cwd) -- (it found no git when it started)
send("shell hidden", "Edited a.txt (turn 5)")
local h = tool("t5-hidden")
T.assert(h and h.via == "Bash" and h.add == 1 and h.rm == 0, "the hidden edit should be found: " .. vim.inspect(h and { h.name, h.add, h.rm, h.hint }))
T.assert(h.hint:match("^tracked%.txt · "), "the hint should name tracked.txt only: " .. h.hint)
T.pass("in a git tree, a shell call's edit to an unnamed file is found")

T.done()

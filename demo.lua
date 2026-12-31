-- nvim --clean -u demo.lua     a made-up session, to look at and to press keys in
local root = vim.fs.dirname(vim.uv.fs_realpath(debug.getinfo(1, "S").source:sub(2)))
vim.o.termguicolors = true
_G.T = dofile(root .. "/tests/lib.lua")
vim.api.nvim_create_autocmd("VimEnter", { callback = function()
  local doc, r, n = require("engine").new(), T.rng(os.time()), 30
  local start = {}
  for i = 1, n do T.turn(start, i, r, false) end
  doc:apply(start)
  local busy = false
  local function answer()
    if busy then return end
    busy, n = true, n + 1
    local c = {}
    T.turn(c, n, r, false)
    local last = table.remove(c)
    local text = last.text
    last.text, last.pace = "", "words"
    c[#c + 1] = last
    doc:apply(c)
    local at, timer = 1, vim.uv.new_timer()
    timer:start(300, 60, vim.schedule_wrap(function()
      if at > #text then if not timer:is_closing() then timer:close() end busy = false return end
      local e = select(2, text:find("^.%S*%s*", at + r(30))) or #text
      doc:apply({ { append = last.set, text = text:sub(at, e) } })
      at = e + 1
    end))
  end
  local function on(e)
    if e.action == "answer" then answer()
    elseif e.action == "split" then
      vim.cmd("vsplit | enew")
      doc:view({ follow = true, on = on, keys = { a = "answer", s = "split" } })
    else
      local x = e.node
      doc:apply({ { set = x, open = not doc.content.nodes[x].open } })
    end
  end
  doc:view({ follow = true, on = on, keys = { a = "answer", s = "split" } })
  vim.o.laststatus = 0
  vim.o.ruler = false
  vim.api.nvim_echo({ { " a: an answer comes   Enter: open or close work   d: its details   s: a second window", "Comment" } }, false, {})
end })

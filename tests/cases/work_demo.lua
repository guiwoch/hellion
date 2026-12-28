-- The `anim work` demo turn: one work block, folded, telling the story.
local root = vim.env.HELLION_ROOT
local T = dofile(root .. "/tests/lib.lua")
local S = T.start_hellion(root)
local tw, tb = T.win("Hellion transcript")
local cw, cb = T.win("Hellion compose")
T.assert(tw and tb and cw and cb, "windows not ready")
T.wait(5000, function() return S.acp and S.acp.session_id ~= nil end, "acp session_id")
local snaps = {}
local function snap(tag)
  local out = { "--- " .. tag }
  for l = 1, vim.api.nvim_buf_line_count(tb) do
    local m = S.marks[l]
    local pre = ""
    for _, c in ipairs(m and m.row and m.row.pre or {}) do pre = pre .. c[1] end
    out[#out + 1] = pre .. (vim.api.nvim_buf_get_lines(tb, l - 1, l, false)[1] or "")
  end
  snaps[#snaps + 1] = table.concat(out, "\n")
end
vim.api.nvim_buf_set_lines(cb, 0, -1, false, { "anim work" })
S.send()
T.wait(8000, function() return T.find_line(tb, "Install into the user prefix") ~= nil end, "mid turn")
snap("mid turn")
T.wait(20000, function() return S.effective() == "idle" and T.find_line(tb, "Done: the adapter") ~= nil end, "turn end")
vim.wait(600)
snap("folded at end")
local g
for _, m in pairs(S.marks) do if m.kind == "work" and not m.parent then g = m.key end end
S.work_open[g] = true
S.redraw()
snap("open")
local f = io.open(vim.env.HT_OUT .. ".snap", "w"); f:write(table.concat(snaps, "\n")); f:close()
T.pass("work demo renders")
T.done()

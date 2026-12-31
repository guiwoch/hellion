-- Wraps the word being typed as soon as it reaches the right edge, and returns
-- the screen rows the window's text needs, with room for the insert cursor.
local api = vim.api
local ns = api.nvim_create_namespace("hellion_text_rows")

-- When the cursor's line ends exactly at the edge, the cursor after it goes to
-- one more row. nvim_win_text_height does not count that row (without it, nvim
-- scrolls the text away: "<<" on an empty row), and nvim leaves the last word
-- behind until its next character. Blank cells before the word, as many as it
-- has, take it to the next row now, where that character would put it.
return function(win)
  local buf = api.nvim_win_get_buf(win)
  api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  local width = api.nvim_win_get_width(win) - vim.fn.getwininfo(win)[1].textoff
  local lnum = api.nvim_win_get_cursor(win)[1]
  local cells = vim.fn.virtcol({ lnum, "$" }, 0, win) - 1
  local full = width > 0 and cells > 0 and cells % width == 0
  if full then
    local line = api.nvim_buf_get_lines(buf, lnum - 1, lnum, false)[1]
    local start = #line
    while start > 0 and not vim.o.breakat:find(line:sub(start, start), 1, true) do start = start - 1 end
    local word = vim.fn.strdisplaywidth(line:sub(start + 1))
    -- (a word as wide as the row has nowhere to go: nvim splits it)
    if start > 0 and word > 0 and word < width then
      api.nvim_buf_set_extmark(buf, ns, lnum - 1, start,
        { virt_text = { { (" "):rep(word) } }, virt_text_pos = "inline", right_gravity = false })
      full = false
    end
  end
  return api.nvim_win_text_height(win, {}).all + (full and 1 or 0)
end

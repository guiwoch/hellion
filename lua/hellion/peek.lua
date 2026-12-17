-- Floating peek for message images and d2 diagrams (<leader>ap).
local api = vim.api
local md = require("hellion.markdown")

local M = {}

function M.attach(S)
  local peek_win, peek_img
  local function peek_close()
    if peek_img then pcall(function() peek_img:close() end) end
    if peek_win then pcall(function() peek_win:close() end) end
    peek_win, peek_img = nil, nil
  end

  local function peek(srcs, i, title)
    peek_close()
    if not (Snacks and Snacks.image) then
      return vim.notify("Peek needs snacks.nvim's image module", vim.log.levels.WARN)
    end
    local back = api.nvim_get_current_win()
    local name = #srcs > 1 and (" %s %d/%d "):format(title, i, #srcs) or (" " .. title .. " ")
    local w = Snacks.win({
      show = false, enter = true, position = "float", border = "rounded", backdrop = false,
      title = name, title_pos = "center", width = 20, height = 5,
      wo = { winblend = 0 },
      keys = {
        q = function() peek_close(); pcall(api.nvim_set_current_win, back) end,
        ["<Esc>"] = function() peek_close(); pcall(api.nvim_set_current_win, back) end,
        n = function() if srcs[i + 1] then peek(srcs, i + 1, title) end end,
        p = function() if srcs[i - 1] then peek(srcs, i - 1, title) end end,
      },
    })
    w:open_buf()
    local shown = false
    local opts = Snacks.config.merge({}, Snacks.image.config.doc, {
      inline = false,
      max_width = math.floor(vim.o.columns * 0.8),
      max_height = math.floor(vim.o.lines * 0.8),
      on_update_pre = function()
        if not shown and peek_img then
          shown = true
          local loc = peek_img:state().loc
          w.opts.width, w.opts.height = loc.width, loc.height
          w:show()
        end
      end,
    })
    peek_win, peek_img = w, Snacks.image.placement.new(w.buf, srcs[i], opts)
  end

  local diagram_dir = (vim.env.XDG_RUNTIME_DIR or "/tmp") .. "/hellion/diagrams"
  local function draw_diagram(d)
    if d.lang ~= "d2" then return vim.notify("Only d2 diagrams have a picture") end
    vim.fn.mkdir(diagram_dir, "p")
    local out = ("%s/%s.svg"):format(diagram_dir, vim.fn.sha256(d.body):sub(1, 16))
    if vim.uv.fs_stat(out) then return peek({ out }, 1, "diagram") end
    vim.notify("Drawing the diagram…")
    vim.system(vim.list_extend(vim.deepcopy(md.D2), { out }), { stdin = d.body, text = true },
      vim.schedule_wrap(function(res)
        if res.code ~= 0 then
          return vim.notify("d2 could not draw it:\n" .. (res.stderr or ""), vim.log.levels.ERROR)
        end
        peek({ out }, 1, "diagram")
      end))
  end

  S.peek_images = function(srcs, i) peek(srcs, i or 1, "image") end

  function S.peek_here()
    -- in the compose box: reply quote if on a ↪N block, else the image under the cursor
    if S.compose_buf and api.nvim_get_current_buf() == S.compose_buf then
      if S.reply_peek and S.reply_peek() then return end
      if S.compose_images then
        local srcs, i = S.compose_images()
        if #srcs > 0 then return peek(srcs, i or 1, "image") end
      end
      return vim.notify("No image or reply quote here: <C-v> pastes an image, q in history quotes a passage")
    end
    local m = S.marks[api.nvim_win_get_cursor(S.win)[1]]
    if api.nvim_get_current_win() ~= S.win then m = nil end
    if m then
      local cur = api.nvim_win_get_cursor(S.win)
      local item, k = require("hellion.render").image_at(S, cur[1], cur[2])
      if item and item.images and item.images[k] then return peek(item.images, k, "image") end
    end
    if m and m.row and m.row.diagram then return draw_diagram(m.row.diagram) end
    if m and m.item and m.item.images then return peek(m.item.images, 1, "image") end
    for l = api.nvim_win_get_cursor(S.win)[1], 1, -1 do
      local mk = S.marks[l]
      if mk and mk.item and mk.item.images then return peek(mk.item.images, 1, "image") end
      if mk and mk.kind == "user" and mk.off == 0 then break end
    end
    vim.notify("Nothing to peek at here: put the cursor on a message with images or a d2 block")
  end
end

return M

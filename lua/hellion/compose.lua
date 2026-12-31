-- Compose split: scratch input buffer, paste/image tracking, and slash commands.
local api = vim.api

local M = {}
local MAX_COMPOSE = 8

function M.attach(S)
  if not (S.driver and S.driver.send) then return end

  -- Pasted images: [Image #N] in the text, as the agent gets it; images[N]
  -- its file. Highlighted as in the transcript; <leader>ap shows them.
  local images = {}
  local ns_paste = api.nvim_create_namespace("hellion_paste")
  local ns_img = api.nvim_create_namespace("hellion_image")

  -- every [Image #N] with a file: { n, row, col, end_col }, in order
  local function markers()
    local out = {}
    if not (S.compose_buf and api.nvim_buf_is_valid(S.compose_buf)) then return out end
    for i, line in ipairs(api.nvim_buf_get_lines(S.compose_buf, 0, -1, false)) do
      for a, n, b in line:gmatch("()%[Image #(%d+)%]()") do
        n = tonumber(n)
        if images[n] then out[#out + 1] = { n = n, row = i - 1, col = a - 1, end_col = b - 1 } end
      end
    end
    return out
  end
  local function highlight()
    if not (S.compose_buf and api.nvim_buf_is_valid(S.compose_buf)) then return end
    api.nvim_buf_clear_namespace(S.compose_buf, ns_img, 0, -1)
    for _, m in ipairs(markers()) do
      api.nvim_buf_set_extmark(S.compose_buf, ns_img, m.row, m.col, { end_col = m.end_col, hl_group = "HellionImage" })
    end
  end

  -- A message back in the box (a rewind): its [Image #N] markers are its
  -- images again, the k-th marker the message's k-th file
  function S.compose_set(text, files)
    images = {}
    if S.replies_clear then S.replies_clear() end
    api.nvim_buf_clear_namespace(S.compose_buf, ns_paste, 0, -1)
    local k = 0
    for n in text:gmatch("%[Image #(%d+)%]") do
      k = k + 1
      if files and files[k] then images[tonumber(n)] = files[k] end
    end
    api.nvim_buf_set_lines(S.compose_buf, 0, -1, false, vim.split(text, "\n", { plain = true }))
    highlight()
  end

  -- for <leader>ap: the files in the text, and which one is under the cursor
  function S.compose_images()
    local files, at = {}, nil
    local cur = api.nvim_win_get_cursor(0)
    for i, m in ipairs(markers()) do
      files[i] = images[m.n]
      if m.row == cur[1] - 1 and cur[2] >= m.col and cur[2] < m.end_col then at = at or i end
    end
    return files, at
  end

  local image_dir = (vim.env.XDG_RUNTIME_DIR or "/tmp") .. "/hellion/images"

  -- The clipboard's image, written to a new file in image_dir: its path; nil
  -- when the clipboard holds no image; nil and true when saving it failed.
  local function image_path(ext)
    vim.fn.mkdir(image_dir, "p")
    return ("%s/%d-%d.%s"):format(image_dir, os.time(), vim.uv.hrtime() % 1e6, ext)
  end

  local function wayland_image()
    local res = vim.system({ "wl-paste", "--list-types" }, { text = true }):wait()
    if res.code ~= 0 then return nil end
    local types = vim.split(res.stdout, "\n", { trimempty = true })
    local mime = vim.tbl_contains(types, "image/png") and "image/png" or nil
    for _, t in ipairs(types) do
      if not mime and t:match("^image/") then mime = t end
    end
    if not mime then return nil end
    local path = image_path(mime:match("^image/(%w+)") or "png")
    res = vim.system({ "sh", "-c", 'wl-paste --type "$1" > "$2"', "sh", mime, path }):wait()
    if res.code ~= 0 then return nil, true end
    return path
  end

  -- macOS, always as a PNG. A copied file counts only if it is an image itself
  -- (Finder also puts the file's icon on the clipboard).
  local MAC_IMAGE = [[
ObjC.import("AppKit");
function run(argv) {
  const pb = $.NSPasteboard.generalPasteboard;
  const url = pb.stringForType("public.file-url");
  let data;
  if (!url.isNil()) {
    const img = $.NSImage.alloc.initWithContentsOfURL($.NSURL.URLWithString(url));
    if (img.isNil()) return "none";
    data = img.TIFFRepresentation;
  } else {
    const png = pb.dataForType("public.png");
    if (!png.isNil()) return png.writeToFileAtomically(argv[0], true) ? "ok" : "failed";
    data = pb.dataForType("public.tiff");
  }
  if (data.isNil()) return "none";
  const rep = $.NSBitmapImageRep.imageRepWithData(data);
  if (rep.isNil()) return "failed";
  const out = rep.representationUsingTypeProperties($.NSBitmapImageFileTypePNG, $({}));
  return !out.isNil() && out.writeToFileAtomically(argv[0], true) ? "ok" : "failed";
}]]
  local function mac_image()
    local path = image_path("png")
    local res = vim.system({ "osascript", "-l", "JavaScript", "-e", MAC_IMAGE, path }, { text = true }):wait()
    local said = vim.trim(res.stdout or "")
    if res.code == 0 and said == "ok" then return path end
    return nil, res.code ~= 0 or said ~= "none"
  end

  local function clipboard_image()
    if vim.fn.executable("wl-paste") == 1 then return wayland_image() end
    if vim.fn.has("mac") == 1 then return mac_image() end
  end

  local function paste_clipboard()
    local path, failed = clipboard_image()
    if failed then return vim.notify("Could not save the clipboard image", vim.log.levels.ERROR) end
    if not path then
      local text = vim.fn.getreg("+")
      if text ~= "" then api.nvim_paste(text, false, -1) end
      return
    end
    local n = 1
    for k in pairs(images) do n = math.max(n, k + 1) end
    images[n] = path
    api.nvim_paste(("[Image #%d]"):format(n), false, -1)
    highlight()
  end

  local function fit_compose()
    if not (S.compose_win and api.nvim_win_is_valid(S.compose_win)) then return end
    local h = require("hellion.text_rows")(S.compose_win)
    local want = math.max(1, math.min(MAX_COMPOSE, h))
    if want ~= api.nvim_win_get_height(S.compose_win) then
      api.nvim_win_set_height(S.compose_win, want)
    end
    if h <= MAX_COMPOSE then
      api.nvim_win_call(S.compose_win, function() vim.fn.winrestview({ topline = 1, skipcol = 0 }) end)
    end
  end
  S.fit_compose = fit_compose

  local function send()
    local lines = api.nvim_buf_get_lines(S.compose_buf, 0, -1, false)
    local text = table.concat(lines, "\n")
    local trimmed = vim.trim(text)
    if S.ASK.typing then return S.ASK.take(trimmed) end
    if S.panel and trimmed ~= "" then require("hellion.picker").close(S) end
    if S.rewind and S.driver_actions and S.driver_actions.rewind_cancel and trimmed ~= "" then
      S.driver_actions.rewind_cancel()
      vim.wait(400)
    end
    if trimmed ~= "" and S.driver and S.driver.hold_send and S.driver.hold_send(S) then return end
    if trimmed == "" then return end

    local expanded = false
    if S.replies_expand then
      lines, expanded = S.replies_expand(lines)
    end
    text = table.concat(lines, "\n")
    trimmed = vim.trim(text)
    if trimmed == "" then return end

    -- Compute pasted vs typed byte ranges.
    local segs = {}
    if expanded then
      segs = { { trimmed, false } }
    else
      local at = { 0 }
      for i = 1, #lines do at[i + 1] = at[i] + #lines[i] + 1 end
      local ranges = {}
      for _, m in ipairs(api.nvim_buf_get_extmarks(S.compose_buf, ns_paste, 0, -1, { details = true })) do
        local s = at[m[2] + 1] + m[3]
        local e = at[(m[4].end_row or m[2]) + 1] + (m[4].end_col or m[3])
        if e > s then ranges[#ranges + 1] = { s, e } end
      end
      table.sort(ranges, function(a, b) return a[1] < b[1] end)
      local pos = 0
      for _, r in ipairs(ranges) do
        if r[1] > pos then segs[#segs + 1] = { text:sub(pos + 1, r[1]), false } end
        local s = math.max(r[1], pos)
        if r[2] > s then segs[#segs + 1] = { text:sub(s + 1, r[2]), true }; pos = r[2] end
      end
      if pos < #text then segs[#segs + 1] = { text:sub(pos + 1), false } end
      while segs[1] and segs[1][1]:match("^%s*$") do table.remove(segs, 1) end
      while segs[#segs] and segs[#segs][1]:match("^%s*$") do table.remove(segs) end
      segs[1][1] = segs[1][1]:gsub("^%s+", "")
      segs[#segs][1] = segs[#segs][1]:gsub("%s+$", "")
    end

    if not (S.driver and S.driver.send and S.driver.send(S, segs, images, trimmed)) then
      return
    end

    images = {}
    if S.replies_clear then S.replies_clear() end
    api.nvim_buf_clear_namespace(S.compose_buf, ns_paste, 0, -1)
    api.nvim_buf_clear_namespace(S.compose_buf, ns_img, 0, -1)
    api.nvim_buf_set_lines(S.compose_buf, 0, -1, false, {})
    if api.nvim_win_get_height(S.compose_win) ~= 1 then api.nvim_win_set_height(S.compose_win, 1) end
    vim.cmd("stopinsert")
    api.nvim_set_current_win(S.win)
    S.following = true
    api.nvim_win_set_cursor(S.win, { api.nvim_buf_line_count(S.buf), 0 })
  end
  S.send = send

  -- A message from outside the viewer (an integration: another agent through
  -- herdr), sent as one of yours would be. Your draft in the compose box and
  -- your cursor stay where they are. false: not sent.
  function S.receive(text)
    text = vim.trim(text or "")
    if text == "" or S.ASK.typing then return false end
    return (S.driver and S.driver.send and S.driver.send(S, { { text, false } }, {}, text)) and true or false
  end

  -- What is in the box, to carry across a hot reload: text, images, what was
  -- pasted, the cursor, and whether you were typing in it.
  function S.compose_state()
    local pastes = {}
    for _, m in ipairs(api.nvim_buf_get_extmarks(S.compose_buf, ns_paste, 0, -1, { details = true })) do
      pastes[#pastes + 1] = { m[2], m[3], m[4].end_row or m[2], m[4].end_col or m[3] }
    end
    local imgs = {}
    for n, f in pairs(images) do imgs[tostring(n)] = f end
    local here = api.nvim_get_current_win() == S.compose_win
    return { lines = api.nvim_buf_get_lines(S.compose_buf, 0, -1, false), images = imgs, pastes = pastes,
      replies = S.replies_state and S.replies_state() or nil,
      cursor = api.nvim_win_get_cursor(S.compose_win), focused = here,
      insert = here and vim.fn.mode():match("^i") ~= nil }
  end
  function S.compose_restore(st)
    api.nvim_buf_set_lines(S.compose_buf, 0, -1, false, st.lines or {})
    images = {}
    for n, f in pairs(st.images or {}) do images[tonumber(n)] = f end
    for _, r in ipairs(st.pastes or {}) do
      pcall(api.nvim_buf_set_extmark, S.compose_buf, ns_paste, r[1], r[2],
        { end_row = r[3], end_col = r[4], right_gravity = true, end_right_gravity = false })
    end
    if S.replies_restore then S.replies_restore(st.replies) end
    highlight()
    if S.fit_compose then S.fit_compose() end
    if st.focused then
      api.nvim_set_current_win(S.compose_win)
      pcall(api.nvim_win_set_cursor, S.compose_win, st.cursor)
      if st.insert then vim.cmd("startinsert") end
    end
  end

  vim.o.laststatus = 0
  vim.cmd("botright 1new")
  S.compose_win = api.nvim_get_current_win()
  S.compose_buf = api.nvim_get_current_buf()
  vim.bo[S.compose_buf].buftype = "nofile"
  vim.bo[S.compose_buf].bufhidden = "hide"
  vim.bo[S.compose_buf].swapfile = false
  vim.bo[S.compose_buf].filetype = "hellion"
  pcall(vim.treesitter.start, S.compose_buf, "markdown")
  api.nvim_buf_set_name(S.compose_buf, "Hellion compose")
  vim.b[S.compose_buf].snacks_scope = false
  vim.b[S.compose_buf].snacks_indent = false

  do
    local orig, before = vim.paste, nil
    local function pos(lines, off)
      for i, l in ipairs(lines) do
        if off <= #l then return i - 1, off end
        off = off - #l - 1
      end
      return #lines - 1, #lines[#lines]
    end
    vim.paste = function(lines, phase)
      if api.nvim_get_current_buf() ~= S.compose_buf then return orig(lines, phase) end
      if phase == -1 or phase == 1 then before = table.concat(api.nvim_buf_get_lines(S.compose_buf, 0, -1, false), "\n") end
      local r = orig(lines, phase)
      if (phase == -1 or phase == 3) and before then
        local now = api.nvim_buf_get_lines(S.compose_buf, 0, -1, false)
        local new = table.concat(now, "\n")
        local p = 0
        while p < #before and p < #new and before:byte(p + 1) == new:byte(p + 1) do p = p + 1 end
        local q = 0
        while q < #before - p and q < #new - p and before:byte(#before - q) == new:byte(#new - q) do q = q + 1 end
        if #new - q > p then
          local sr, sc = pos(now, p)
          local er, ec = pos(now, #new - q)
          api.nvim_buf_set_extmark(S.compose_buf, ns_paste, sr, sc,
            { end_row = er, end_col = ec, right_gravity = true, end_right_gravity = false })
        end
        before = nil
      end
      return r
    end
  end

  api.nvim_create_autocmd("WinLeave", { buffer = S.compose_buf, callback = function()
    if S.ASK.typing and not table.concat(api.nvim_buf_get_lines(S.compose_buf, 0, -1, false), ""):match("%S") then
      S.ASK.typing = nil
    end
  end })
  api.nvim_create_autocmd({ "InsertEnter", "FileType" }, { buffer = S.compose_buf, callback = function()
    vim.schedule(function() pcall(function() require("nvim-ts-autotag.internal").detach(S.compose_buf) end) end)
  end })

  local wo = vim.wo[S.compose_win]
  wo.winfixheight = true
  wo.wrap = true
  wo.linebreak = true
  wo.spell = false
  wo.number = false
  wo.relativenumber = false
  wo.signcolumn = "no"
  wo.foldcolumn = "0"
  wo.cursorline = false
  wo.statuscolumn = "%#HellionUserBar#%{v:lnum == 1 && v:virtnum == 0 ? ' ❯ ' : '   '}"
  wo.winhighlight = "HellionUserBar:HellionPrompt"
  api.nvim_set_current_win(S.win)

  api.nvim_create_autocmd({ "TextChanged", "TextChangedI", "TextChangedP", "CursorMoved", "CursorMovedI" },
    { buffer = S.compose_buf, callback = fit_compose })
  api.nvim_create_autocmd({ "TextChanged", "TextChangedI", "TextChangedP" },
    { buffer = S.compose_buf, callback = highlight })
  api.nvim_create_autocmd("VimResized", { callback = fit_compose })

  local cmap = function(modes, lhs, rhs, desc)
    vim.keymap.set(modes, lhs, rhs, { buffer = S.compose_buf, desc = desc })
  end
  cmap("n", "<CR>", function()
    if S.reply_jump_history and S.reply_jump_history(true) then return end
    send()
  end, "Jump to quoted passage (on ↪N), or send to agent")
  cmap({ "n", "i" }, "<C-s>", send, "Send to agent")
  cmap({ "n", "i" }, "<C-CR>", send, "Send to agent")
  cmap("i", "<C-k>", function()
    vim.cmd.stopinsert()
    if api.nvim_win_is_valid(S.win) then api.nvim_set_current_win(S.win) end
  end, "Back to the transcript")
  cmap("i", "<C-v>", paste_clipboard, "Paste the clipboard (an image becomes [Image #N]; <leader>ap shows it)")

  -- Slash command completion (fed by S.driver.commands(S))
  do
    local list, by_name
    local function load_cmds()
      list, by_name = {}, {}
      local raw = S.driver and S.driver.commands and S.driver.commands(S) or {}
      for _, c in ipairs(raw) do
        if not by_name[c.name] then
          by_name[c.name] = c
          list[#list + 1] = c
        end
      end
    end

    local ns_cmd = api.nvim_create_namespace("hellion_cmd")
    local function mark()
      api.nvim_buf_clear_namespace(S.compose_buf, ns_cmd, 0, -1)
      local first = api.nvim_buf_get_lines(S.compose_buf, 0, 1, false)[1] or ""
      local name = not S.ASK.typing and first:match("^/([%w:_%-]+)")
      if not name then return end
      if not by_name then load_cmds() end
      local c = by_name[name]
      if not c then return end
      api.nvim_buf_set_extmark(S.compose_buf, ns_cmd, 0, 0, { end_col = #name + 1, hl_group = "HellionCommand" })
      if c.hint and first:match("^/[%w:_%-]+%s*$") and api.nvim_buf_line_count(S.compose_buf) == 1 then
        api.nvim_buf_set_extmark(S.compose_buf, ns_cmd, 0, #first,
          { virt_text = { { (first:match("%s$") and "" or " ") .. c.hint, "HellionDim" } }, virt_text_pos = "inline" })
      end
    end
    function S.refresh_commands()
      list, by_name = nil, nil
      mark()
    end

    local function matching(typed)
      if not list then load_cmds() end
      local low, tiers, rest = typed:lower(), { {}, {}, {}, {} }, {}
      for _, c in ipairs(list) do
        local n = c.name:lower()
        local t = n == low and 0 or n:sub(1, #low) == low and 1
          or (n:find("[:%-]" .. vim.pesc(low)) and 2) or (n:find(low, 1, true) and 3)
        if t == 0 then table.insert(tiers[1], 1, c)
        elseif t then table.insert(tiers[t], c)
        else rest[#rest + 1] = c.name end
      end
      if #low > 1 and #tiers[1] + #tiers[2] + #tiers[3] == 0 then
        for _, n in ipairs(vim.fn.matchfuzzy(rest, typed)) do table.insert(tiers[4], by_name[n]) end
      end
      local found = {}
      for _, t in ipairs(tiers) do vim.list_extend(found, t) end
      return found
    end

    local menu = { found = {}, sel = 1 }
    local ns_menu = api.nvim_create_namespace("hellion_cmd_menu")
    local MAX = 8
    local function close()
      if menu.win and api.nvim_win_is_valid(menu.win) then api.nvim_win_close(menu.win, true) end
      menu.win, menu.found = nil, {}
    end
    local function draw()
      local found = menu.found
      if #found == 0 then return close() end
      menu.buf = (menu.buf and api.nvim_buf_is_valid(menu.buf)) and menu.buf or api.nvim_create_buf(false, true)
      local h = math.min(MAX, #found)
      local top = math.max(1, math.min(menu.sel - math.floor(h / 2), #found - h + 1))
      local w = api.nvim_win_get_width(S.compose_win)
      local namew = 0
      for i = top, top + h - 1 do namew = math.max(namew, #found[i].name + 1) end
      namew = math.min(namew, math.floor(w / 2))
      local lines, mks = {}, {}
      for i = top, top + h - 1 do
        local c = found[i]
        local name = "/" .. c.name
        if vim.fn.strdisplaywidth(name) > namew then name = vim.fn.strcharpart(name, 0, namew - 1) .. "…" end
        local l = " " .. name .. (" "):rep(math.max(0, namew - vim.fn.strdisplaywidth(name)) + 2) .. c.desc
        if vim.fn.strdisplaywidth(l) > w then l = vim.fn.strcharpart(l, 0, w - 1) .. "…" end
        lines[#lines + 1] = l
        mks[#mks + 1] = { #lines - 1, #name + 1, i == menu.sel }
      end
      api.nvim_buf_set_lines(menu.buf, 0, -1, false, lines)
      api.nvim_buf_clear_namespace(menu.buf, ns_menu, 0, -1)
      for _, m in ipairs(mks) do
        api.nvim_buf_set_extmark(menu.buf, ns_menu, m[1], 0, { end_col = m[2], hl_group = "HellionCommand" })
        api.nvim_buf_set_extmark(menu.buf, ns_menu, m[1], m[2], { end_row = m[1] + 1, hl_group = "HellionDim", hl_eol = false, strict = false })
        if m[3] then api.nvim_buf_set_extmark(menu.buf, ns_menu, m[1], 0, { line_hl_group = "PmenuSel", priority = 50 }) end
      end
      local cfg = { relative = "win", win = S.compose_win, anchor = "SW", row = 0, col = 0,
        width = w, height = h, style = "minimal", focusable = false, zindex = 60 }
      if menu.win and api.nvim_win_is_valid(menu.win) then
        api.nvim_win_set_config(menu.win, cfg)
      else
        cfg.noautocmd = true
        menu.win = api.nvim_open_win(menu.buf, false, cfg)
        vim.wo[menu.win].winhighlight = "Normal:Pmenu"
      end
    end

    local function suggest()
      if api.nvim_get_current_buf() ~= S.compose_buf or api.nvim_get_mode().mode ~= "i" or S.ASK.typing then
        return close()
      end
      local r, col = unpack(api.nvim_win_get_cursor(0))
      local typed = r == 1 and (api.nvim_get_current_line():sub(1, col)):match("^/([%w:_%-]*)$")
      if not typed then return close() end
      if typed ~= menu.typed or not menu.win then menu.found, menu.sel, menu.typed = matching(typed), 1, typed end
      draw()
    end

    local function take()
      local c = menu.found[menu.sel]
      if not c then return end
      local col = api.nvim_win_get_cursor(S.compose_win)[2]
      local line = api.nvim_buf_get_lines(S.compose_buf, 0, 1, false)[1] or ""
      local after = line:sub(col + 1):gsub("^[%w:_%-]*", ""):gsub("^%s*", "")
      local text = "/" .. c.name .. " "
      api.nvim_buf_set_lines(S.compose_buf, 0, 1, false, { text .. after })
      api.nvim_win_set_cursor(S.compose_win, { 1, #text })
      close()
      menu.typed = nil
      mark()
    end

    local ok_blink, blink = pcall(require, "blink.cmp")
    local use_blink = ok_blink and pcall(function()
      local source = {}
      function source.new() return setmetatable({}, { __index = source }) end
      function source:get_trigger_characters() return { "/" } end
      function source:get_completions(ctx, done)
        local r, col = ctx.cursor[1], ctx.cursor[2]
        local before = (ctx.line or ""):sub(1, col)
        if r ~= 1 or S.ASK.typing or not before:match("^/[%w:_%-]*$") then
          return done({ items = {}, is_incomplete_forward = true, is_incomplete_backward = true })
        end
        if not list then load_cmds() end
        local kind = require("blink.cmp.types").CompletionItemKind.Keyword
        local items = {}
        for i, c in ipairs(list) do
          items[i] = { label = "/" .. c.name, filterText = c.name, kind = kind,
            labelDetails = { description = c.desc }, sortText = ("%04d"):format(i),
            documentation = c.full ~= "" and { kind = "markdown", value = c.full } or nil,
            textEdit = { newText = "/" .. c.name .. " ",
              range = { start = { line = 0, character = 0 }, ["end"] = { line = 0, character = col } } } }
        end
        done({ items = items, is_incomplete_forward = false, is_incomplete_backward = false })
      end
      package.loaded["hellion.commands"] = source
      if not require("blink.cmp.config").sources.providers.hellion then
        blink.add_source_provider("hellion", { name = "Hellion", module = "hellion.commands" })
      end
      require("blink.cmp.config").sources.per_filetype.hellion = { "hellion" }
    end)
    if not use_blink then vim.b[S.compose_buf].completion = false end

    api.nvim_create_autocmd({ "TextChangedI", "CursorMovedI" }, { buffer = S.compose_buf, callback = function()
      if not use_blink then suggest() end
      mark()
    end })
    api.nvim_create_autocmd("TextChanged", { buffer = S.compose_buf, callback = mark })
    api.nvim_create_autocmd({ "InsertLeave", "BufLeave" }, { buffer = S.compose_buf, callback = close })
    local function key(lhs, fn)
      if use_blink then return end
      vim.keymap.set("i", lhs, function()
        if not (menu.win and api.nvim_win_is_valid(menu.win)) then return api.nvim_replace_termcodes(lhs, true, false, true) end
        vim.schedule(fn)
        return ""
      end, { buffer = S.compose_buf, expr = true, replace_keycodes = false, desc = "Slash commands" })
    end
    local function move(d)
      return function()
        menu.sel = (menu.sel - 1 + d) % #menu.found + 1
        draw()
      end
    end
    key("<C-y>", take)
    key("<Tab>", take)
    key("<CR>", take)
    key("<C-n>", move(1))
    key("<Down>", move(1))
    key("<C-p>", move(-1))
    key("<Up>", move(-1))
  end
end

return M

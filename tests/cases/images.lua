-- Images: [Image #N] highlighted in the compose box and the transcript,
-- previewable before sending, put back with their files by a rewind, never
-- split by the wrap; <CR> on one in the transcript opens it.
local root = vim.env.HELLION_ROOT
local fake = vim.env.HELLION_FAKE
local T = dofile(root .. "/tests/lib.lua")
local S = T.start_hellion(root)
local api = vim.api

local tw, tb = T.win("Hellion transcript")
local cw, cb = T.win("Hellion compose")
T.assert(tw and tb and cw and cb, "windows not ready")
T.wait(5000, function() return S.acp and S.acp.session_id ~= nil end, "acp session_id")

-- a 1x1 PNG
local png = vim.base64.decode("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==")
local function png_file(name)
  local p = fake .. "/" .. name
  local f = assert(io.open(p, "wb"))
  f:write(png)
  f:close()
  return p
end
local function line() return api.nvim_buf_get_lines(cb, 0, 1, false)[1] end
local ns_img = api.nvim_get_namespaces()["hellion_image"]
local function highlighted()
  local out = {}
  for _, m in ipairs(api.nvim_buf_get_extmarks(cb, ns_img, 0, -1, { details = true })) do
    out[#out + 1] = api.nvim_buf_get_text(cb, m[2], m[3], m[2], m[4].end_col, {})[1]
  end
  return table.concat(out, "|")
end

-- 1. Pasting an image writes [Image #1], highlighted
vim.env.FAKE_CLIPBOARD_IMAGE = png_file("clip.png")
api.nvim_set_current_win(cw)
api.nvim_buf_set_lines(cb, 0, -1, false, { "see " })
api.nvim_win_set_cursor(cw, { 1, 4 })
vim.fn.maparg("<C-v>", "i", false, true).callback()
vim.env.FAKE_CLIPBOARD_IMAGE = nil
T.assert(line():find("[Image #1]", 1, true), "after paste: " .. line())
T.assert(highlighted() == "[Image #1]", "highlighted: " .. highlighted())
T.pass("compose: a pasted image is [Image #1], highlighted")

-- 2. A message put back (as a rewind does): its images with it, previewable
local a, b = png_file("a.png"), png_file("b.png")
S.compose_set("first [Image #1] then [Image #2] end", { a, b })
T.assert(line() == "first [Image #1] then [Image #2] end", "put back: " .. line())
T.assert(highlighted() == "[Image #1]|[Image #2]", "highlighted: " .. highlighted())
api.nvim_win_set_cursor(cw, { 1, #"first [Image #1] then [Im" })
local files, at = S.compose_images()
T.assert(#files == 2 and files[1] == a and files[2] == b, "compose images: " .. vim.inspect(files))
T.assert(at == 2, "<leader>ap under the cursor should be image 2, got " .. tostring(at))
-- typed text next to a label is not highlighted with it
api.nvim_buf_set_text(cb, 0, #"first [Image #1]", 0, #"first [Image #1]", { "typed" })
api.nvim_exec_autocmds("TextChanged", { buffer = cb })
T.assert(highlighted() == "[Image #1]|[Image #2]", "highlight took in typed text: " .. highlighted())
T.pass("compose: images put back with a message, highlighted, previewable")

-- 2b. Carried across a hot reload: text, images, pastes
api.nvim_win_set_cursor(cw, { 1, #line() })
vim.paste({ " pasted text" }, -1)
local st = vim.json.decode(vim.json.encode(S.compose_state()))
api.nvim_buf_set_lines(cb, 0, -1, false, {})
S.compose_restore(st)
T.assert(line():find("pasted text", 1, true) and line():find("[Image #2]", 1, true), "restored: " .. line())
local fs2 = S.compose_images()
T.assert(#fs2 == 2 and fs2[2] == b, "restored images: " .. vim.inspect(fs2))
local ns_paste = api.nvim_get_namespaces()["hellion_paste"]
T.assert(#api.nvim_buf_get_extmarks(cb, ns_paste, 0, -1, {}) >= 1, "restored pastes")
T.pass("compose: carried across a reload with its images and pastes")

-- 3. Sent with their files
S.compose_set("first [Image #1] then [Image #2] end", { a, b })
S.send()
T.wait(5000, function() return S.effective() == "idle" and T.find_line(tb, "Edited a.txt") ~= nil end, "turn")
local sent
for l in T.read_file(fake .. "/acp.log"):gmatch("[^\n]+") do
  local ok, o = pcall(vim.json.decode, l)
  if ok and o.method == "session/prompt" then sent = o.params.prompt end
end
local n_img = 0
for _, blk in ipairs(sent or {}) do if blk.type == "image" then n_img = n_img + 1 end end
T.assert(n_img == 2, "two image blocks expected, got " .. n_img)
T.pass("compose: sent with both files attached")

-- 4. In the transcript: highlighted, <CR> on it opens that image
local l0 = T.find_line(tb, "first")
T.assert(l0, "message not drawn")
local text = api.nvim_buf_get_lines(tb, l0 - 1, l0, false)[1]
local ts = text:find("[Image", 1, true)
T.assert(ts, "transcript row: " .. text)
local s2 = text:find("[Image", ts + 1, true)
local opened
S.peek_images = function(srcs, i) opened = srcs[i] end
api.nvim_set_current_win(tw)
api.nvim_win_set_cursor(tw, { l0, s2 + 2 })
T.keys("<CR>")
T.wait(1000, function() return opened ~= nil end, "<CR> on the image")
T.assert(opened == b, "opened " .. tostring(opened))
T.pass("transcript: <CR> on an image opens it")

-- 4b. An image at the very start of a message is highlighted too
api.nvim_set_current_win(cw)
S.compose_set("[Image #1] at the start", { a })
S.send()
T.wait(5000, function() return S.effective() == "idle" and T.find_line(tb, "at the start") ~= nil end, "start turn")
local ls = T.find_line(tb, "at the start")
local mk = S.marks[ls]
T.assert(mk.row.imgs and #mk.row.imgs == 1, "image at the start not found: " .. vim.inspect(mk.row.text) .. " " .. vim.inspect(mk.row.hls))
local found = false
for _, h in ipairs(mk.row.hls) do if h[3] == "HellionImage" and h[1] == 0 and (h[4] or 100) > 100 then found = true end end
T.assert(found, "image at the start not highlighted above base text: " .. vim.inspect(mk.row.hls))
T.pass("transcript: an image at the start of a message is highlighted")

-- 4c. A queued/steered message with an image keeps both higher-priority highlight and header hint
S.items[#S.items + 1] = { kind = "queued", id = "img-queued", ts = "13:08", text = "[Image #1]", images = { a } }
S.redraw()
local lq = T.find_line(tb, "[Image\194\160#1]")
for l = vim.api.nvim_buf_line_count(tb), 1, -1 do
  if S.marks[l] and S.marks[l].item and S.marks[l].item.id == "img-queued" and S.marks[l].row.imgs then lq = l; break end
end
local mq = S.marks[lq]
local q_hl = false
for _, h in ipairs(mq.row.hls) do if h[3] == "HellionImage" and (h[4] or 100) > 100 then q_hl = true end end
T.assert(q_hl, "queued image missing higher-priority highlight: " .. vim.inspect(mq.row.hls))
local head_tail = S.marks[lq - 1] and S.marks[lq - 1].row and S.marks[lq - 1].row.tail
local tail_text = ""
for _, c in ipairs(head_tail or {}) do tail_text = tail_text .. c[1] end
T.assert(tail_text:find("1 image", 1, true) and tail_text:find("sent while working", 1, true),
  "queued image header tail: " .. tail_text)
T.pass("transcript: queued message image keeps highlight priority and image header")

-- 5. Many images in a long message: no label split by the wrap
local many, fs = {}, {}
for i = 1, 15 do many[#many + 1] = ("word%d and some filler text [Image #%d]"):format(i, i); fs[i] = a end
api.nvim_set_current_win(cw)
S.compose_set(table.concat(many, " "), fs)
S.send()
T.wait(5000, function() return S.effective() == "idle" and T.find_line(tb, "word15") ~= nil end, "long turn")
local count = 0
for l, m in pairs(S.marks) do
  if m.row and m.item and m.item.text and m.item.text:find("word15", 1, true) then
    local t = api.nvim_buf_get_lines(tb, l - 1, l, false)[1]
    T.assert(not t:find("%[Image$") and not t:find("^#%d+%]"), "a split label: " .. t)
    count = count + #(m.row.imgs or {})
  end
end
T.assert(count == 15, "15 images expected in the transcript, got " .. count)
T.pass("transcript: no image label split by the wrap")

T.done()

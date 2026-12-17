-- Feature parity test: / command colouring & hints, @file mentions, !command shell mode.
local root = vim.env.HELLION_ROOT
local fake = vim.env.HELLION_FAKE
local T = dofile(root .. "/tests/lib.lua")
local S = T.start_hellion(root)
local driver = vim.env.HELLION_AGENT or "acp"

local tw, tb = T.win("Hellion transcript")
local cw, cb = T.win("Hellion compose")
T.assert(tw and tb and cw and cb, "windows not ready")

if driver == "acp" then
  T.wait(5000, function() return S.acp and S.acp.session_id ~= nil and #(S.acp_commands or {}) > 0 end, "acp commands")
else
  T.wait(5000, function() return #S.items > 0 end, "claude transcript load")
end

-- 1. Slash command colouring and inline argument hint in compose buffer (both drivers)
vim.api.nvim_set_current_win(cw)
vim.api.nvim_buf_set_lines(cb, 0, -1, false, { "/compact" })
vim.api.nvim_exec_autocmds("TextChanged", { buffer = cb })
local ns_cmd = vim.api.nvim_get_namespaces()["hellion_cmd"]
T.assert(ns_cmd, driver .. ": hellion_cmd namespace missing")
local marks = vim.api.nvim_buf_get_extmarks(cb, ns_cmd, 0, -1, { details = true })
local has_hl, has_hint = false, false
for _, m in ipairs(marks) do
  local d = m[4] or {}
  if d.hl_group == "HellionCommand" then has_hl = true end
  if d.virt_text then
    for _, chunk in ipairs(d.virt_text) do
      if chunk[1]:find("what to keep", 1, true) then has_hint = true end
    end
  end
end
T.assert(has_hl, driver .. ": /compact not coloured with HellionCommand")
T.assert(has_hint, driver .. ": /compact missing inline argument hint")
T.pass(driver .. ": / command colouring and inline hint work")

if driver == "acp" then
  -- 2. !command shell mode: runs locally, shows Bash tool output, feeds next prompt
  vim.api.nvim_buf_set_lines(cb, 0, -1, false, { "!echo hello_from_bang" })
  S.send()
  T.wait(4000, function()
    for _, it in ipairs(S.acp.main) do
      if it.kind == "tool" and it.output and it.output.body:find("hello_from_bang", 1, true) then return true end
    end
    return false
  end, "acp !command output")
  local log_before = T.read_file(fake .. "/acp.log")
  T.assert(not log_before:find('"session/prompt"', 1, true), "acp: !command should not trigger session/prompt")
  T.pass("acp: !command runs locally and renders output in transcript")

  -- 3. @file mention + queued !command context on next prompt
  vim.api.nvim_buf_set_lines(cb, 0, -1, false, { "please check @a.txt. cc user@example.com" })
  S.send()
  T.wait(4000, function()
    return S.effective() == "idle" and T.read_file(fake .. "/acp.log"):find('"session/prompt"', 1, true) ~= nil
  end, "acp prompt with @file and !cmd context")

  local log = T.read_file(fake .. "/acp.log")
  local got_bash_ctx, got_file_res, got_email_res = false, false, false
  for line in log:gmatch("[^\n]+") do
    local ok, obj = pcall(vim.json.decode, line)
    if ok and obj and obj.method == "session/prompt" then
      for _, blk in ipairs(obj.params and obj.params.prompt or {}) do
        if blk.type == "text" and blk.text:find("<bash-input>echo hello_from_bang</bash-input>", 1, true)
          and blk.text:find("<bash-stdout>hello_from_bang</bash-stdout>", 1, true) then
          got_bash_ctx = true
        elseif blk.type == "resource" and blk.resource then
          if blk.resource.uri:find("a.txt", 1, true) and blk.resource.text == "initial\n" then
            got_file_res = true
          end
          if blk.resource.uri:find("example.com", 1, true) then
            got_email_res = true
          end
        end
      end
    end
  end
  T.assert(got_bash_ctx, "acp: !command output not passed as <bash-input>/<bash-stdout> on next prompt")
  T.assert(got_file_res, "acp: @a.txt not attached as ACP resource block")
  T.assert(not got_email_res, "acp: email address mistakenly attached as @file")
  T.pass("acp: @file mention attached and !command context forwarded")

  -- 4. Bare /model opens INLINE transcript panel (no floating window), with effort bar
  local wins_before = #vim.api.nvim_list_wins()
  local prompts_before = 0
  for line in T.read_file(fake .. "/acp.log"):gmatch("[^\n]+") do
    if line:find('"session/prompt"', 1, true) then prompts_before = prompts_before + 1 end
  end
  vim.api.nvim_buf_set_lines(cb, 0, -1, false, { "/model" })
  S.send()
  T.wait(2000, function() return S.panel ~= nil and T.text(tb):find("Opus", 1, true) ~= nil end, "acp inline /model panel")
  T.assert(#vim.api.nvim_list_wins() == wins_before, "acp: /model opened a floating window instead of inline panel")
  local panel_txt = T.text(tb)
  T.assert(panel_txt:find("Effort:", 1, true) and panel_txt:find("[Medium]", 1, true),
    "acp: /model inline panel missing Effort bar:\n" .. panel_txt)

  -- Step effort right with <Right>, then pick option 2 (Haiku) with digit 2
  T.keys("<Right>")
  T.wait(2000, function() return T.text(tb):find("[High]", 1, true) ~= nil end, "acp effort step right")
  T.keys("2")
  T.wait(2000, function() return S.panel == nil end, "acp model pick closes panel")
  local prompts_after = 0
  for line in T.read_file(fake .. "/acp.log"):gmatch("[^\n]+") do
    if line:find('"session/prompt"', 1, true) then prompts_after = prompts_after + 1 end
  end
  T.assert(prompts_after == prompts_before, "acp: bare /model should not send session/prompt")
  -- (the panel closes before the request reaches the agent: wait for it)
  T.wait(2000, function() return T.read_file(fake .. "/acp.log"):find('"haiku"', 1, true) ~= nil end,
    "acp: model switch to haiku not sent")
  T.pass("acp: bare /model opens inline transcript panel with effort bar and digit pick")

  -- 5. /usage opens inline progress bars (no floating window), Esc closes
  vim.api.nvim_buf_set_lines(cb, 0, -1, false, { "/usage" })
  S.send()
  T.wait(2000, function() return S.panel ~= nil and T.text(tb):find("40%% used") ~= nil end, "acp inline /usage panel")
  T.assert(#vim.api.nvim_list_wins() == wins_before, "acp: /usage opened a floating window")
  T.assert(T.text(tb):find("█", 1, true), "acp: /usage missing visual progress bar")
  T.keys("<Esc>")
  T.wait(2000, function() return S.panel == nil end, "acp /usage Esc close")
  T.pass("acp: /usage renders inline progress bars and Esc closes")
end

T.done()

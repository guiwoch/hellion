-- A Claude transcript (.jsonl) as a list of items, near enough to what a session holds: real text to try drawing on.
-- whole: as it is, without the cuts same.lua needs
return function(path, most, whole)
  local items, calls, n = {}, {}, 0
  local function add(kind, x) n = n + 1 x.kind, x.id = kind, "i" .. n items[n] = x return x end
  local function words(c) if type(c) == "string" then return c end
    local t = {} for _, b in ipairs(c or {}) do if b.type == "text" then t[#t + 1] = b.text end end return table.concat(t, "\n") end
  local function flat(x)
    if whole then return x end -- (no tabs or carriage returns, see same.lua)
    if type(x) == "string" then return (x:gsub("\t", "    "):gsub("\r", "")) end
    if type(x) == "table" then for k, v in pairs(x) do x[k] = flat(v) end end
    return x
  end
  local function clipped(s) -- (short lines in blocks of code, see same.lua)
    if whole then return s end
    local code, t = false, vim.split(s, "\n")
    for i, x in ipairs(t) do
      if x:find("^%s*```") then code = not code elseif code then t[i] = vim.fn.strcharpart(x, 0, 45) end
    end
    return table.concat(t, "\n")
  end
  for l in io.lines(path) do
    if n >= most then break end
    local ok, e = pcall(vim.json.decode, l, { luanil = { object = true, array = true } })
    if ok then flat(e) end
    local m = ok and not e.isSidechain and e.message
    if m and e.type == "user" then
      local said = type(m.content) == "string" and m.content or ""
      for _, b in ipairs(type(m.content) == "table" and m.content or {}) do
        if b.type == "tool_result" and calls[b.tool_use_id] then
          calls[b.tool_use_id].output = { body = words(b.content), lang = "", error = b.is_error or nil }
        elseif b.type == "text" then said = said .. b.text end
      end
      if said ~= "" and not e.isMeta then add("user", { text = said, ts = "12:00" }) end
    elseif m and e.type == "assistant" then
      for _, b in ipairs(m.content) do
        if b.type == "text" and b.text:find("%S") then add("text", { text = clipped(b.text) })
        elseif b.type == "thinking" and b.thinking:find("%S") then add("thought", { text = b.thinking })
        elseif b.type == "tool_use" then
          local i = b.input
          local it = add("tool", { name = ((whole or #b.name < 6) and b.name or "Tool"), -- (short, see same.lua)
            hint = (tostring(i.command or i.file_path or i.pattern or ""):gsub("\n.*", "")) })
          if i.command then it.input = { body = i.command, lang = "bash" } end
          if i.old_string and i.new_string then
            local lines, a, r = {}, 0, 0
            for _, t in ipairs(vim.split(i.old_string, "\n")) do lines[#lines + 1] = "-" .. t r = r + 1 end
            for _, t in ipairs(vim.split(i.new_string, "\n")) do lines[#lines + 1] = "+" .. t a = a + 1 end
            it.diff, it.add, it.rm = { { file = i.file_path, hunks = { { old = 7, new = 7, lines = lines } } } }, a, r
          end
          calls[b.id] = it
        end
      end
    end
  end
  return items
end

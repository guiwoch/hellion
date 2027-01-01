-- What runs beside a conversation: the list of it, and what stands over one of them when it is looked at. Plain data in, plain data out.
-- A task: { id, kind = "agent" | "shell", title, state, done, bad, start, ended (seconds), tools, tokens, now, type, model, command, last }
local look, clock = require("hellion.ui.look"), require("hellion.ui.status").clock
local M = { LINGER = 30 } -- (s: how long one that ended stays in the list)

local function join(...) return table.concat(vim.tbl_filter(function(x) return x and x ~= "" end, { ... }), " · ") end
local function took(t, now) return t.start and clock((t.done and t.ended or now or os.time()) - t.start) or nil end
local function figures(t, now, unit)
  return join(t.tools and ("%d tool%s"):format(t.tools, t.tools == 1 and "" or "s") or "", (t.tokens or 0) > 0 and ("%dk%s"):format(math.floor(t.tokens / 1000 + 0.5), unit) or "", took(t, now))
end

-- the list. s: { state = the session's, tasks, shown = id of the one in the window (nil: the conversation), all, help, now }
function M.describe(s)
  local out, now = {}, s.now or os.time()
  local function put(id, parts, x) out[#out + 1] = vim.tbl_extend("force", { set = id, kind = "line", margin = 2, parts = parts }, x or {}) end
  local function entry(id, icon, hl, title, facts)
    local on = s.shown == id or not s.shown and id == "session"
    put(id, { { on and "▸ " or "  ", "HellionHeading" }, { icon, hl }, { " " }, { title, on and "HellionBold" or "HellionText", cut = true } })
    if facts ~= "" then put(id .. "/facts", { { "    " }, { facts, "HellionDim", cut = true } }, { under = id }) end
  end
  entry("session", "●", s.state == "idle" and "HellionDim" or "HellionToolName", "Session", s.state or "")
  local any = false
  for _, g in ipairs({ { "agent", "Agents" }, { "shell", "Shells" } }) do
    local first = true
    for _, t in ipairs(s.tasks) do
      if t.kind == g[1] and (s.all or not t.done or t.ended and now - t.ended < M.LINGER) then
        if first then put(g[1], { { g[2], "HellionHeading" } }, { gap = 1 }) end
        first, any = false, true
        local facts = t.kind == "agent" and join(t.type, figures(t, now, ""), t.done and "done" or t.now) or t.done and join(t.last, took(t, now)) or join(took(t, now), t.now)
        entry(t.id, t.bad and "✗" or t.done and "✓" or "⠿", t.bad and "HellionToolError" or t.done and "HellionToolDone" or "HellionShell", t.title, facts)
      end
    end
  end
  if not any then put("none", { { "  nothing in the background", "HellionDim" } }, { gap = 1 }) end
  if s.help then
    for i, k in ipairs({ { "<CR>", "show it on the left" }, { "x", "stop it" }, { "X", "stop all agents" }, { "H", "show / hide the ended ones" }, { "-", "back here, from a task" },
      { "<leader>at", "close the list" }, { "?", "hide the keys" } }) do put("key" .. i, { { ("  %-11s %s"):format(k[1], k[2]), "HellionDim" } }, { gap = i == 1 and 1 or 0 }) end
  else put("keys", { { "? keys", "HellionDim" } }, { gap = 1 }) end
  return out
end

-- What stands over a task's own conversation, and all of a shell's. s: see conversation.lua; s.view: the task, a shell's with body = what it put out
function M.head(s, put)
  local t, n = s.view, 0
  local function row(parts, x) n = n + 1 put("view" .. n, vim.tbl_extend("force", { kind = "line", indent = look.IN, margin = look.TEXT, parts = parts }, x or {})) end
  local at = t.ended and os.date("%H:%M", t.ended) or nil
  if t.kind == "agent" then
    row({ { "Agent", "HellionToolName" }, { "  " }, { t.title, "HellionHeading", cut = true } })
    row({ { join(t.type, t.model), "HellionToolHint" }, { "  " .. figures(t, s.now, " tokens") .. "  ", "HellionDim" }, { t.done and "done " .. (at or "") or "running", t.done and "HellionToolDone" or "HellionToolName" } })
    if t.now and not t.done then row({ { "now", "HellionDim" }, { "  " }, { t.now, "HellionToolHint", cut = true } }) end
    row({ { "- the list", "HellionDim" } })
    if s.items[1] and s.items[1].kind == "text" then row({ { "Report", "HellionHeading" } }, { gap = 1 }) end
    return
  end
  local function code(id, text, lang, gap) -- (as in an answer)
    local fence = "```"
    for ticks in text:gmatch("`+") do if #ticks >= #fence then fence = ticks .. "`" end end
    put("view/" .. id, { kind = "markdown", style = "hellion", indent = look.IN, margin = look.TEXT, gap = gap, text = fence .. lang .. "\n" .. text .. "\n" .. fence })
  end
  row({ { "Shell", "HellionShell" }, { "  " }, { t.title, "HellionHeading", cut = true } })
  row({ { t.done and join(t.last or t.state, at, took(t, s.now)) or "running " .. (took(t, s.now) or ""), t.bad and "HellionToolError" or t.done and "HellionToolDone" or "HellionShell" } })
  row({ { "- the list", "HellionDim" } })
  if (t.command or "") ~= "" then code("command", t.command, "bash", 1) end
  row({ { "Output", "HellionHeading" } }, { gap = 1 })
  if (t.body or "") ~= "" then code("output", t.body, "", 1)
  else row({ { "(no output yet)", "HellionDim" } }, { gap = 1 }) end
end

return M

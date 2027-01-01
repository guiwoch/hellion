-- A question or an approval, and what was picked so far. Plain data in, plain data out.
-- it.ask: { title, permission, no_other, questions = { { header, question, multi, options = { { label, description } }, answer, note } } }
-- picks: per question { set = { [i] = true }, other = your own words }
local look = require("hellion.ui.look")
local M = {}

local function mark(q, on) return q.multi and (on and "☑ " or "☐ ") or on and "● " or "○ " end
local function one_line(s) return (s:gsub("%s+", " ")) end

function M.ready(it, picks)
  for i in ipairs(it.ask.questions or {}) do
    local p = (picks or {})[i]
    if not (p and (next(p.set) or p.other and p.other ~= "")) then return false end
  end
  return true
end

-- Somebody chose `at` ({ q, i } or { send = true }). Returns the picks after it, and what to do now: "send", "write" (their own
-- words, for question at.q), "missing" (not each has an answer), or nil.
function M.choose(it, picks, at)
  picks = vim.deepcopy(picks or {})
  if at.send then return picks, M.ready(it, picks) and "send" or "missing" end
  local qs = it.ask.questions
  local q, p = qs[at.q], picks[at.q] or { set = {} }
  picks[at.q] = p
  if at.i > #(q.options or {}) then return picks, "write" end
  if q.multi then p.set[at.i] = not p.set[at.i] or nil else p.set, p.other = { [at.i] = true }, nil end
  return picks, #qs == 1 and not q.multi and "send" or nil
end
function M.write(it, picks, q, text)
  picks = vim.deepcopy(picks or {})
  local p = picks[q] or { set = {} }
  picks[q] = p
  p.other = text ~= "" and text or nil
  local single = not it.ask.questions[q].multi
  if single and text ~= "" then p.set = {} end
  return picks, #it.ask.questions == 1 and single and text ~= "" and "send" or nil
end

-- add(id, node): see conversation.lua. s: picks { [id] = … }, sending = id, open
function M.describe(it, add, s)
  local qs, waiting, picks = it.ask.questions or {}, not it.output, s.picks and s.picks[it.id] or {}
  local can_pick = waiting and s.sending ~= it.id
  local said = {}
  for _, q in ipairs(qs) do said[#said + 1] = ((q.header or "") ~= "" and q.header .. ": " or "") .. one_line(q.answer or "…") end
  add(it.id, { kind = "line", call = true, stop = "call", indent = look.IN, margin = look.BAND, guide = look.BODY, open = waiting or s.open[it.id] or false, parts = {
    { "⏺", waiting and "HellionHeading" or "HellionToolDone" }, { it.ask.permission and " Approve" or " Ask", "HellionToolName" }, { "  ", "HellionDim" },
    { waiting and (it.ask.title or "waiting for your answer") or table.concat(said, " · "), waiting and "HellionHeading" or "HellionToolHint", cut = true } } })
  local function row(name, parts, x)
    x = vim.tbl_extend("force", { kind = "text", under = it.id, indent = 4, margin = look.DEEP, parts = parts, hang = 2 }, x or {})
    if x.at then x.keys = { ["<CR>"] = "choose" } end
    add(it.id .. "/" .. name, x)
  end
  for qi, q in ipairs(qs) do
    local p, chosen, known = picks[qi] or { set = {} }, {}, {}
    for l in (q.answer or ""):gmatch("[^,]+") do chosen[vim.trim(l)] = true end
    row(qi, { { (q.header or "") ~= "" and q.header .. "  " or "", "HellionBold" }, { q.question, "HellionText" } }, { hang = 0, gap = qi > 1 and 1 or nil })
    for i, o in ipairs(q.options or {}) do
      known[o.label] = true
      local on = waiting and p.set[i] or not waiting and (chosen[o.label] or q.answer == o.label)
      row(qi .. "/" .. i, { { mark(q, on), on and "HellionToolDone" or "HellionDim" }, { o.label, on and "HellionBold" or "HellionText" },
        { (o.description or "") ~= "" and "  " .. o.description or "", "HellionDim" } }, { at = can_pick and { q = qi, i = i } or nil })
    end
    if waiting and not it.ask.no_other then
      local own = (p.other or "") ~= "" and one_line(p.other)
      row(qi .. "/other", { { mark(q, own), own and "HellionToolDone" or "HellionDim" }, { own or "other…", own and "HellionBold" or "HellionDim" } },
        { at = can_pick and { q = qi, i = #(q.options or {}) + 1 } or nil })
    elseif q.answer and not (not q.multi and known[q.answer]) then
      local own = {}
      for l in q.answer:gmatch("[^,]+") do if not known[vim.trim(l)] then own[#own + 1] = vim.trim(l) end end
      if #own > 0 then row(qi .. "/own", { { "✎ ", "HellionToolDone" }, { one_line(table.concat(own, ", ")), "HellionBold" } }) end
    end
    if not waiting and (q.note or "") ~= "" then row(qi .. "/note", { { "note  ", "HellionDim" }, { q.note, "HellionNote" } }, { hang = 6 }) end
  end
  if waiting and (#qs > 1 or qs[1] and qs[1].multi) then
    row("send", { { "▶ send", M.ready(it, picks) and "HellionHeading" or "HellionDim" } }, { gap = 1, at = can_pick and { send = true } or nil })
  end
  if waiting and s.sending == it.id then row("sending", { { "sending…", "HellionDim" } }) end
end

return M

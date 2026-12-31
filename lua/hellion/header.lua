-- The top of a session's transcript: the logo, and what you are talking to
-- (beside the logo where there is room, else under it). In a window too narrow for
-- the logo, only the facts: the h* names Hellion.
--
-- Only what seldom changes belongs here. The transcript is repainted from its
-- first changed row, so each change here repaints all of it: fine for a model you
-- pick, not for what moves on its own (the context, the limits, the branch).
-- Those are on the status bar.
local logo = require("hellion.logo")
local md = require("hellion.markdown")

local M = {}

local GAP = 4 -- columns between the logo and the facts beside it
local TOP = 1 -- logo rows above the first of them: level with the small letters
local SEP = " · "

-- Each fact is a list of { text, group }: a title, then the rest in one quiet
-- color, so it reads as a caption to the logo and not as a second status bar.
--
-- The same lines for every agent, in the same order, so only what every agent
-- can fill. A line for one agent alone needs a good reason.
local function facts(S)
  local label, model = S.acp_label or "acp", S.model_label or { name = "connecting…" }
  return {
    { { "h*", "HellionHeading" }, { label, "HellionBold" } }, -- (as multiplexers show it: integrations/)
    { { model.name, "HellionNote" }, { model.effort and (" " .. model.effort) or "", "HellionDim" } },
    { { vim.fn.fnamemodify(S.cwd or vim.fn.getcwd(), ":~"), "HellionNote" } },
    { { "v" .. require("hellion.version"), "HellionDim" }, spare = true },
  }
end

local function fact_width(fact)
  local n = 0
  for _, seg in ipairs(fact) do n = n + md.width(seg[1]) end
  return n
end

local function append(r, segs)
  for _, seg in ipairs(segs) do
    r.hls[#r.hls + 1] = { #r.text, #r.text + #seg[1], seg[2] }
    r.text = r.text .. seg[1]
  end
end

local function beside(rows, list)
  for i, fact in ipairs(list) do
    local r = rows[TOP + i]
    r.text = r.text .. (" "):rep(logo.WIDTH + GAP - md.width(r.text))
    append(r, fact)
  end
end

-- As many facts to a row as fit, never one split over two. One wider than the
-- row alone (a deep folder) keeps its end; a spare one gets no row of its own.
local function under(rows, list, w, pre)
  local r, used
  for _, fact in ipairs(list) do
    local n = fact_width(fact)
    if n > w then
      local text = fact[1][1]
      fact, n = { { "…" .. vim.fn.strcharpart(text, vim.fn.strchars(text) - w + 1), fact[1][2] } }, w
    end
    if r and used + md.width(SEP) + n <= w then
      append(r, { { SEP, "HellionRule" } })
      used = used + md.width(SEP)
    elseif r and fact.spare then
      break
    else
      r, used = md.row("", {}, { pre = pre }), 0
      rows[#rows + 1] = r
    end
    append(r, fact)
    used = used + n
  end
end

function M.rows(S, w, pre)
  local rows, list = logo.WIDTH <= w and logo.rows(pre) or {}, facts(S)
  local widest = 0
  for _, fact in ipairs(list) do widest = math.max(widest, fact_width(fact)) end
  if logo.WIDTH + GAP + widest <= w then
    beside(rows, list)
  else
    if #rows > 0 then rows[#rows + 1] = md.row("", {}, { pre = pre }) end
    under(rows, list, w, pre)
  end
  return rows
end

return M

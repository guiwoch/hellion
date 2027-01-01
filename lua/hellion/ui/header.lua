-- The top of a conversation: the logo, and what you are talking to: beside it where there is room, else under it.
-- In a window too narrow for the logo, only the facts.
-- data: label, model { name, effort }, cwd. Only what seldom changes belongs here.
local blocks, look, logo = require("engine").blocks, require("hellion.ui.look"), require("hellion.logo")
local GAP, TOP, SEP = 4, 1, " · " -- columns between logo and facts; logo rows above the first fact

-- the same for every agent, in the same order. Each: { { text, highlight }, … }
local function facts(data)
  local model = data.model or { name = "connecting…" }
  return {
    { { "h*", "HellionHeading" }, { data.label or "acp", "HellionBold" } },
    { { model.name, "HellionNote" }, { model.effort and " " .. model.effort or "", "HellionDim" } },
    { { vim.fn.fnamemodify(data.cwd or vim.fn.getcwd(), ":~"), "HellionNote" } },
    { { "v" .. require("hellion.version"), "HellionDim" }, spare = true },
  }
end

local function wide(fact)
  local n = 0
  for _, p in ipairs(fact) do n = n + blocks.width(p[1]) end
  return n
end

blocks.add("hellion.header", function(data, _, width)
  local room = math.max(10, width - look.TEXT)
  local rows, spans, list, widest = {}, {}, facts(data), 0
  local function put(i, parts)
    for _, p in ipairs(parts) do
      vim.list_extend(spans[i], { #rows[i], #rows[i] + #p[1], p[2] })
      rows[i] = rows[i] .. p[1]
    end
  end
  local function new() rows[#rows + 1], spans[#spans + 1] = "", {} return #rows end
  if logo.WIDTH <= room then for i, l in ipairs(logo.LINES) do put(new(), { { l, "HellionLogo" .. i } }) end end
  for _, f in ipairs(list) do widest = math.max(widest, wide(f)) end
  if logo.WIDTH + GAP + widest <= room then
    for i, f in ipairs(list) do
      local at = TOP + i
      rows[at] = rows[at] .. (" "):rep(logo.WIDTH + GAP - blocks.width(rows[at]))
      put(at, f)
    end
    return rows, spans
  end
  if #rows > 0 then new() end
  -- as many to a row as fit, none split over two; one too long alone keeps its end, a spare one gets no row of its own
  local at, used
  for _, f in ipairs(list) do
    local n = wide(f)
    if n > room then
      local s = f[1][1]
      f, n = { { "…" .. vim.fn.strcharpart(s, vim.fn.strchars(s) - room + 1), f[1][2] } }, room
    end
    if at and used + blocks.width(SEP) + n <= room then
      put(at, { { SEP, "HellionRule" } })
      used = used + blocks.width(SEP) + n
    elseif at and f.spare then break
    else at, used = new(), n end
    put(at, f)
  end
  return rows, spans
end)

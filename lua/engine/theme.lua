-- The highlights the engine uses. Every one is `default`: whoever sets it first wins.
local M = {}
local STEPS = require("engine.motion").STEPS
local function blend(a, b, p)
  local out = 0
  for _, m in ipairs({ 65536, 256, 1 }) do
    local x, y = math.floor(a / m) % 256, math.floor(b / m) % 256
    out = out + math.floor(x + (y - x) * p + 0.5) * m
  end
  return out
end
local shades = {} -- by highlight and page: that highlight, closer and closer to the page's colour

local function look(name) return vim.api.nvim_get_hl(0, { name = name, link = false }) end
function M.page() return look("Normal").bg or (vim.o.background == "dark" and 0x101010 or 0xF8F8F8) end
function M.behind(name) return look(name).bg end

-- a highlight, its text so far from the colour behind it (0 to 1; at 0 it can't be seen)
function M.shade(name, behind, level)
  local key = name .. " " .. behind
  local s = shades[key]
  if not s then
    local h = look(name)
    s = { n = vim.tbl_count(shades), h = h, fg = h.fg or look("EngineText").fg or look("Normal").fg or (vim.o.background == "dark" and 0xE0E0E0 or 0x202020) }
    shades[key] = s
  end
  local i = math.floor(math.max(0, math.min(1, level)) * STEPS + 0.5)
  if not s[i] then
    s[i] = ("EngineShade%d_%d"):format(s.n, i)
    vim.api.nvim_set_hl(0, s[i], vim.tbl_extend("force", s.h, { fg = blend(behind, s.fg, i / STEPS) }))
  end
  return s[i]
end

function M.setup()
  shades = {}
  local function set(n, x) x.default = true vim.api.nvim_set_hl(0, n, x) end
  for n, l in pairs({ Text = "Normal", Faint = "Comment", Title = "Title", Block = "String", Code = "Special", Link = "Underlined",
    Added = "Added", Removed = "Removed", Error = "DiagnosticError", Band = "Special", Guide = "NonText", Lit = "Special", Cursor = "Cursor" }) do set("Engine" .. n, { link = l }) end
  set("EngineBold", { bold = true })
  set("EngineItalic", { italic = true })
  local n = vim.api.nvim_get_hl(0, { name = "Normal", link = false })
  local dark = vim.o.background == "dark"
  local fg, bg = n.fg or (dark and 0xE0E0E0 or 0x202020), n.bg or (dark and 0x101010 or 0xF8F8F8)
  for i = 1, 8 do set("EngineFade" .. i, { fg = blend(bg, fg, 0.2 + 0.8 * (i - 1) / 7) }) end
end
return M

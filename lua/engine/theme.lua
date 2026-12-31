-- The highlights the engine uses. Every one is `default`: whoever sets it first wins.
local M = {}
local steps = require("engine.motion").STEPS
local function blend(a, b, p)
  local out = 0
  for _, m in ipairs({ 65536, 256, 1 }) do
    local x, y = math.floor(a / m) % 256, math.floor(b / m) % 256
    out = out + math.floor(x + (y - x) * p + 0.5) * m
  end
  return out
end
function M.setup()
  local function set(n, x) x.default = true vim.api.nvim_set_hl(0, n, x) end
  for n, l in pairs({ Text = "Normal", Faint = "Comment", Title = "Title", Block = "String", Code = "Special", Link = "Underlined",
    Added = "Added", Removed = "Removed", Error = "DiagnosticError", Band = "Special", Guide = "NonText" }) do set("Engine" .. n, { link = l }) end
  set("EngineBold", { bold = true })
  set("EngineItalic", { italic = true })
  local n = vim.api.nvim_get_hl(0, { name = "Normal", link = false })
  local dark = vim.o.background == "dark"
  local fg, bg = n.fg or (dark and 0xE0E0E0 or 0x202020), n.bg or (dark and 0x101010 or 0xF8F8F8)
  for i = 1, steps do set("EngineFade" .. i, { fg = blend(bg, fg, 0.2 + 0.8 * (i - 1) / (steps - 1)) }) end
end
return M

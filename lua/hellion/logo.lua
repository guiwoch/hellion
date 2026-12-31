-- The Hellion wordmark, in Braille, and its bands of gold.
local md = require("hellion.markdown")

local M = {}

local LINES = {
  "   ⣠⣤⣴⣶⣶⠇ ⣤⣶⠂         ⣀⣠⡄ ⣀⣠⡄⢀⣠⡄",
  "    ⢉⣿⣿⠏ ⣰⣿⠏  ⣀⣤⣤⣤⣤  ⣸⣿⡏ ⣸⣿⡏ ⣀⣭⠄  ⣀⣤⣦⣀  ⢀⣀⣤⣤⣤⣤⡄",
  "⣀⣠⣤⣶⣾⣿⣿⣿⣿⣿⡟ ⢠⣾⣟⣉⣩⣿⡟ ⢠⣿⡿ ⢠⣿⡿ ⢠⣿⡟ ⢠⣿⡿⠁⢹⣿⡇ ⣼⣿⠋⠉⣽⣿⠃",
  "   ⣰⣿⡿⠁⢀⣾⡿⠁⢀⣾⡿⠛⠛⠛⠛⠁⢀⣾⡿⠁⢀⣾⡿⠁⢀⣾⡿⠁⢀⣾⡿ ⢀⣼⡿ ⣰⣿⠏ ⣰⣿⠏",
  "  ⢰⡿⠋⠁ ⣾⠟⠁ ⢸⣿⣷⣶⣶⠟⠁ ⣾⠟⠁ ⣾⠟⠁ ⣾⠟⠁ ⠘⠻⣿⣶⠿⠋⠁⢰⡿⠋  ⣿⣿⡶⠂",
  "  ⠈    ⠁           ⠁   ⠁   ⠁     ⠈    ⠈    ⠈⠁",
}

M.WIDTH = 0
for _, line in ipairs(LINES) do M.WIDTH = math.max(M.WIDTH, md.width(line)) end

-- Each row's color, by palette name (the config's `palette` can change them).
-- A Braille character has one color, so the letters are drawn to change where the
-- rows do: `shine` caps every letter, `gold` starts at the H's crossbar and
-- `shade` where the feet start to narrow.
local BANDS = { "shine", "shine", "gold", "gold", "shade", "shade" }

function M.highlights(C)
  for i, name in ipairs(BANDS) do vim.api.nvim_set_hl(0, "HellionLogo" .. i, { fg = C[name] }) end
end

function M.rows(pre)
  local rows = {}
  for i, line in ipairs(LINES) do
    rows[i] = md.row(line, { { 0, #line, "HellionLogo" .. i } }, { pre = pre })
  end
  return rows
end

return M

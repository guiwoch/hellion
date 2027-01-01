-- Colours of code, from tree-sitter: { [line] = { from, to, highlight, … } }, bytes, 0-based.
local MAX_BYTES, MAX_LINES = 65536, 600
return function(lines, lang)
  local out = {}
  if not lang or lang == "" or #lines > MAX_LINES then return out end
  local text = table.concat(lines, "\n")
  if #text > MAX_BYTES then return out end
  local ts = vim.treesitter
  lang = ts.language.get_lang(lang) or lang
  local ok, added = pcall(ts.language.add, lang)
  if not ok or not added then return out end
  local good, query = pcall(ts.query.get, lang, "highlights")
  if not good or not query then return out end
  local made, parser = pcall(ts.get_string_parser, text, lang)
  if not made or not parser then return out end
  local parsed, trees = pcall(parser.parse, parser)
  if not parsed or not trees or not trees[1] then return out end
  pcall(function()
    for id, node in query:iter_captures(trees[1]:root(), text, 0, -1) do
      local name = query.captures[id]
      if name:byte() ~= 95 and name ~= "spell" and name ~= "nospell" then
        local r0, c0, r1, c1 = node:range()
        for r = r0, r1 do
          local a, b = r == r0 and c0 or 0, r == r1 and c1 or #(lines[r + 1] or "")
          if b > a then
            local o = out[r + 1] or {}
            out[r + 1] = o
            local n = #o
            o[n + 1], o[n + 2], o[n + 3] = a, b, "@" .. name .. "." .. lang
          end
        end
      end
    end
  end)
  return out
end

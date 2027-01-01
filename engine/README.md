# engine

Turns descriptions into what is on screen in an nvim window, and keeps it right while
they change: text that streams, blocks that open and close, windows of any width. What
you are reading stays still, and nothing gets slower as the content gets longer.

It knows nothing about what it shows. Working name.

    nvim --clean -u demo.lua

## Use

    local doc = require("engine").new()
    local view = doc:view({
      follow = true,                       -- stay at the end while the cursor is there
      free = 0.25,                         -- and keep this part of the window empty below it
      keys = { q = "close" },              -- key -> action
      on = function(e) … end,              -- { action, node, data, key }: it tells, you act
    })
    doc:apply({
      { set = "q1", kind = "quote", band = { "▍ ", "Special" }, text = "Why?" },
      { set = "w1", kind = "line", text = "worked", right = "12s", open = false, keys = { ["<CR>"] = "work" } },
      { set = "d1", under = "w1", kind = "diff", text = "+ one\n- two" },
      { set = "a1", kind = "markdown", text = "", pace = "words", gap = 1 },
    })
    doc:apply({ { append = "a1", text = "Because " } })

Changes are plain data:

| | |
|---|---|
| `set = id` | makes it (with `kind`; `under`, `before` say where) or changes the given fields |
| `append = id, text` | more text at its end |
| `remove = id` | with all under it |

Fields every node knows: `text`, `open`, `hidden`, `gap` (empty rows above), `keys`,
`indent` (cells further in than what it is under), `guide` (`{ text, highlight, cells further in }`: a line beside
all under it), `pace` (words, letters: let text out evenly), `motion` (`false`: new text doesn't fade in).

`doc:apply(changes, how)`: how rows that come and go do so: the name of a move (`roll`, `swap`, `come`, `join`), or
`{ rows = move, change = move or tint }`, `change` being for a node's own rows. A change may say it itself: `how = …`.

`doc:reveal(view, id, "top"|"centre"|"bottom")`, `doc:go(view, id, row, whole)` (only the cursor; `row`: a number, or a function that knows the row by its mark; `whole`: with the node's end in sight if it has room), `doc:at(view)` (the node under the cursor, and its kind's mark there), `doc:to_end(view)`, `doc:text(id)`,
`doc:step(view, 1|-1, name)` (to the next node with `stop = name`), `doc:out(view)`, `doc:back(view)` (select what one is in, and in again),
`require("engine").at(win)`.

## Extend

    engine.blocks.add("meter", function(data, text, width, indent) return rows, spans end) -- and more: blocks.lua
    engine.motion.moves.zoom = { ms = 200, at = function(progress) return { old = 0, new = 1, level = progress } end }
    engine.motion.beats.dot = { at = function(now, text, argument) return "Search" end }
    engine.motion.tints.flash = { ms = 200, at = function(progress) return "Search" end }
    engine.motion.paces.slow = function(waiting, ms) return bytes end

## Inside

    content -> flow -> view -> painter -> nvim

| | |
|---|---|
| content | the tree; the only place content lives |
| blocks, markdown, row, wrap | a node and a width -> rows |
| flow | all rows at one width; which row is whose |
| motion, tinting | what time does to how rows look |
| gate | rows that come and go over time: between the flow and the window |
| text, levels | what is copied; which level is selected |
| view | where a window looks, what stays still |
| painter | the only one that writes; knows rows, not nodes |
| input | keys -> actions |
| scheduler | when a frame happens |

Who may use whom, and who may touch windows, is written in `tests/structure.lua`, which fails
when it isn't so. How things look (indents, guides, colours) comes from outside, never from here.

`tests/run.sh` runs everything in about five seconds; `tests/bench.lua` checks the speed limits.
Needs nvim 0.12.

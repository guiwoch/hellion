# rec

Records what a running nvim shows, and answers questions about it: what was on
screen at any moment, what changed between two, what jumped or flickered.

It attaches to the nvim as a second screen, so it gets the very cells the
terminal gets. The recorded program needs no change and doesn't slow down.

    rec start "$SERVER" -o a.rec     # v:servername of the nvim; ctrl-c ends it
    rec summary a.rec                # what happened, in order
    rec problems a.rec               # jumps, flickers, slow keys …; exit 1 if any
    rec show a.rec 1313              # the screen at 1313 ms, as text
    rec diff a.rec 1300 1313         # what changed: "moved down 1  rows 1-24"
    rec play a.rec                   # watch it again, in the terminal

`rec` alone lists every command. `--json` gives any answer as data. Needs nvim
0.12 and `ps`, nothing else.

A program can add its own events to the recording, on the same clock, with
`lua/rec/report.lua`: one function that does nothing while nobody records.

A new rule is one entry in `lua/rec/rules.lua`.

A recording holds everything that was on screen and typed. Its file can be read
by you only; keep it that way.

    tests/run.sh                     # all tests, about 2 seconds

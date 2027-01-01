#!/bin/sh
# the conversation on the engine: alike with today's cell by cell, grown in steps, and its parts kept apart
cd "$(dirname "$0")/.." || exit 1
ulimit -t 120 # (seconds of work for each: nothing that hangs stays behind)
bad=0
if grep -n "vim\.api\|vim\.cmd\|vim\.fn\|vim\.wo\|vim\.bo" lua/hellion/reading.lua lua/hellion/picks.lua lua/hellion/rewind.lua lua/hellion/daemon/things.lua; then echo "FAIL reading, picks, rewind and things are data in, data out: they may not touch nvim"; bad=1; fi
for f in launcher turns conversation sync passing ask acts status draft bar panel tasks; do
  if grep -n "vim\.api\|vim\.cmd\|vim\.fn\|vim\.wo\|vim\.bo" "lua/hellion/ui/$f.lua"; then echo "FAIL $f.lua is data in, data out: it may not touch nvim"; bad=1; fi
done
if grep -rn "set_extmark\|buf_set_lines\|set_virtual" lua/hellion/ui | grep -v "ui/box.lua"; then echo "FAIL only the engine draws (but for the box one types in)"; bad=1; fi
if grep -rhno 'require("hellion[^"]*")' lua/hellion/ui | grep -v 'hellion\.ui\.\|hellion\.logo"\|hellion\.version"\|hellion\.text_rows"'; then echo "FAIL the ui uses itself, the engine and plain facts, nothing else"; bad=1; fi
if grep -rn '(" "):rep([^)]* - ' lua/hellion/ui | grep -v "logo.WIDTH\|names - \|digits\|#lead"; then echo "FAIL bands are the engine's (blocks.edge)"; bad=1; fi
nvim --clean --headless -l tests/parts.lua || bad=1
nvim --clean --headless -l tests/typing.lua & pids=$!
nvim --clean --headless -l tests/app.lua & pids="$pids $!"
nvim --clean --headless -l tests/setup.lua & pids="$pids $!"
nvim --clean --headless -l tests/screen.lua tests/launcher.lua 100 60 & pids="$pids $!"
for n in 1 2 3 4 5 6 7; do nvim --clean --headless -l tests/gallery.lua $n & pids="$pids $!"; done
tests/same.sh & pids="$pids $!"
for seed in 1 2 3; do nvim --clean --headless -l tests/steps.lua $seed & pids="$pids $!"; done
for p in $pids; do wait "$p" || bad=1; done
echo
exit $bad

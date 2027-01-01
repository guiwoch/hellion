#!/bin/sh
# the conversation on the engine: alike with today's cell by cell, grown in steps, and its parts kept apart
cd "$(dirname "$0")/.." || exit 1
bad=0
for f in turns conversation sync passing ask acts; do
  if grep -n "vim\.api\|vim\.cmd\|vim\.fn\|vim\.wo\|vim\.bo" "lua/hellion/ui/$f.lua"; then echo "FAIL $f.lua is data in, data out: it may not touch nvim"; bad=1; fi
done
if grep -rn "set_extmark\|buf_set_lines\|set_virtual" lua/hellion/ui; then echo "FAIL only the engine draws"; bad=1; fi
if grep -rhno 'require("hellion[^"]*")' lua/hellion/ui | grep -v 'hellion\.ui\.\|hellion\.logo"\|hellion\.version"'; then echo "FAIL the ui uses itself, the engine and plain facts, nothing else"; bad=1; fi
if grep -rn '(" "):rep([^)]* - ' lua/hellion/ui | grep -v "logo.WIDTH\|digits\|#lead"; then echo "FAIL bands are the engine's (blocks.edge)"; bad=1; fi
nvim --clean --headless -l tests/parts.lua || bad=1
tests/same.sh & pids=$!
for seed in 1 2 3; do nvim --clean --headless -l tests/steps.lua $seed & pids="$pids $!"; done
for p in $pids; do wait "$p" || bad=1; done
echo
exit $bad

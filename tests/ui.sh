#!/bin/sh
# the conversation on the engine: alike with today's cell by cell, grown in steps, and its parts kept apart
cd "$(dirname "$0")/.." || exit 1
bad=0
for f in turns conversation sync; do
  if grep -n "vim\.api\|vim\.cmd\|vim\.fn\|vim\.wo\|vim\.bo" "lua/hellion/ui/$f.lua"; then echo "FAIL $f.lua is data in, data out: it may not touch nvim"; bad=1; fi
done
if grep -rn "set_extmark\|buf_set_lines\|set_virtual" lua/hellion/ui; then echo "FAIL only the engine draws"; bad=1; fi
tests/same.sh & pids=$!
for seed in 1 2 3; do nvim --clean --headless -l tests/steps.lua $seed & pids="$pids $!"; done
for p in $pids; do wait "$p" || bad=1; done
echo
exit $bad

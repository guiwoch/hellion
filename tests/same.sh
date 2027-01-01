#!/bin/sh
# today's drawing against the engine's, every case at once:  tests/same.sh [CASE:COLUMNS]
cd "$(dirname "$0")/.." || exit 1
tmp=$(mktemp -d); pids=
for c in ${1:-1:140 2:140 3:74 4:100 5:110 6:110 7:110 8:100 9:60 10:100 11:70}; do
  ONLY=${c%:*} WIDE=${c#*:} nvim --clean --headless -l tests/screen.lua tests/same.lua "${c#*:}" 260 >"$tmp/$c" 2>&1 & pids="$pids $!"
done
bad=0; for p in $pids; do wait "$p" || bad=1; done
cat "$tmp"/*; rm -r "$tmp"; exit $bad

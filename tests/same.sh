#!/bin/sh
# today's drawing against the engine's, every case, eight at a time:  tests/same.sh [CASE:COLUMNS …]
cd "$(dirname "$0")/.." || exit 1
tmp=$(mktemp -d)
printf '%s\n' ${@:-1:140 2:140 3:74 4:100 5:110 6:110 7:110 8:100 9:60 10:100 11:70 12:90 13:90 14:90 15:90 16:90 17:90 18:90 19:90 20:90 13:50 19:50 21:90 22:90 23:110 24:90 25:90 26:100 27:70 28:90 29:90} |
  TMP_OUT=$tmp xargs -P 8 -I@ sh -c 'c=@; ONLY=${c%:*} WIDE=${c#*:} nvim --clean --headless -l tests/screen.lua tests/same.lua "${c#*:}" 260 >"$TMP_OUT/$c" 2>&1'
bad=$?
cat "$tmp"/*; rm -r "$tmp"; exit $bad

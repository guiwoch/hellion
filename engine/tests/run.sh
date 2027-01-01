#!/bin/sh
# Every test, at the same time. Fails if any did.  -v: names of all cases
cd "$(dirname "$0")/.." || exit 2
d=$(mktemp -d); trap 'rm -rf "$d"' EXIT
# (a part that hangs is ended after 40 s)
run() { n=$1; shift; perl -e 'alarm 40; exec @ARGV' "$@" > "$d/$n" 2>&1 < /dev/null; echo $? > "$d/$n.code"; }
run pure nvim -l tests/pure.lua 1 12 &
run more nvim -l tests/pure.lua 13 40 &
run structure nvim -l tests/structure.lua &
run window nvim --clean -n --headless -c "lua local ok, e = pcall(dofile, 'tests/window.lua') print(e) vim.cmd('cquit 1')" &
wait
bad=0
for n in structure pure more window; do
  [ "$(cat "$d/$n.code")" = 0 ] || bad=1
  echo "== $n: $(grep -c '^ok' "$d/$n") ok"
  if [ "$1" = -v ]; then cat "$d/$n"; else grep -v '^ok' "$d/$n"; fi
done
exit $bad

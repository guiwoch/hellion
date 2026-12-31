#!/bin/sh
# Every test file at the same time; each prints its cases. Fails if any did.
cd "$(dirname "$0")" || exit 2
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
for t in screens rules live; do
  ( nvim -l ./$t.lua > "$tmp/$t" 2>&1; echo $? > "$tmp/$t.code" ) &
done
wait
bad=0
for t in screens rules live; do echo "== $t"; cat "$tmp/$t"; [ "$(cat "$tmp/$t.code")" = 0 ] || bad=1; done
exit $bad

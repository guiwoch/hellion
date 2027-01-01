#!/bin/sh
# The parsers that give code its colours: fetched and built once, those missing only.   nvim/parsers.sh [LANGUAGE …]
# They go to $XDG_DATA_HOME/hellion/parser. Without them Hellion works the same, and code has no colours.
here=$(cd "$(dirname "$0")" && pwd)
to="${XDG_DATA_HOME:-$HOME/.local/share}/hellion/parser"
mkdir -p "$to" || exit 1
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
one() {
  lang=$1 url=$2 rev=$3 sub=$4
  [ "$(cat "$to/$lang.rev" 2>/dev/null)" = "$rev" ] && [ -f "$to/$lang.so" ] && return 0
  d="$tmp/$lang"; mkdir "$d" || return 1
  curl -fsSL --retry 2 -o "$d.tar.gz" "$url/archive/$rev.tar.gz" && tar -xzf "$d.tar.gz" -C "$d" --strip-components 1 || { echo "FAIL $lang: not fetched" >&2; return 1; }
  s="$d/$sub/src"; objs=
  for f in parser.c scanner.c scanner.cc; do
    [ -f "$s/$f" ] || continue
    case $f in *.cc) c="c++ -std=c++14" ;; *) c="cc -std=c11" ;; esac
    $c -w -O2 -fPIC -I "$s" -c "$s/$f" -o "$d/$f.o" || { echo "FAIL $lang: not built" >&2; return 1; }
    objs="$objs $d/$f.o"
  done
  # (moved in when whole: one in use is never half written)
  case $objs in *.cc.o*) l=c++ ;; *) l=cc ;; esac
  $l -shared -o "$to/$lang.so.$$" $objs && mv "$to/$lang.so.$$" "$to/$lang.so" && echo "$rev" > "$to/$lang.rev" && echo "ok   $lang"
}
n=0
while read -r lang url rev sub; do
  case $lang in '#'*|'') continue ;; esac
  if [ $# -gt 0 ]; then case " $* " in *" $lang "*) ;; *) continue ;; esac; fi
  one "$lang" "$url" "$rev" "$sub" || touch "$tmp/failed" &
  n=$((n + 1)); [ $((n % 4)) = 0 ] && wait
done < "$here/parsers.txt"
wait
[ ! -f "$tmp/failed" ]

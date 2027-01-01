#!/bin/sh
# Run Hellion directly from this checkout/worktree without affecting your live
# ~/.local/state/hellion daemon or ~/.local/share/hellion/install copy.
#
# Usage:
#   scripts/dev.sh [options] [-- hellion-args...]
#
# Options:
#   --live     Connect to your live ~/.local/state/hellion daemon (Lua-only testing)
#   --trace    Enable HELLION_TRACE=1 for ACP wire logging
#   --rebuild  Force cargo build --release for daemon/
#   -h,--help  Show this help
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
live=0
trace=0
rebuild=0

while [ $# -gt 0 ]; do
  case "$1" in
    --live) live=1; shift ;;
    --trace) trace=1; shift ;;
    --rebuild) rebuild=1; shift ;;
    -h|--help) sed -n '2,13s/^# \{0,1\}//p' "$0"; exit 0 ;;
    --) shift; break ;;
    *) break ;;
  esac
done

export HELLION_ENGINE="$root/engine"
[ "$trace" -eq 1 ] && export HELLION_TRACE=1

if [ "$live" -eq 0 ]; then
  tag=$(basename "$root" | tr -cs 'A-Za-z0-9._-' '-')
  export HELLION_HOME="${HELLION_HOME:-/tmp/hellion-dev-$tag}"
  daemon="$root/daemon/target/release/helliond"
  need_build=$rebuild
  if [ ! -x "$daemon" ]; then
    need_build=1
  elif [ -n "$(find "$root/daemon/src" "$root/daemon/Cargo.toml" "$root/daemon/schema.json" -newer "$daemon" 2>/dev/null | head -n 1)" ]; then
    need_build=1
  fi
  if [ "$need_build" -eq 1 ]; then
    echo "dev: building helliond..." >&2
    cargo build --release --manifest-path "$root/daemon/Cargo.toml" >&2
  fi
  export HELLION_DAEMON="$daemon"
fi

exec "$root/bin/hellion" "$@"

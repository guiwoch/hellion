#!/bin/sh
# Full verification gate for the Hellion monorepo:
# version sync + parallel(daemon, engine, rec) -> client UI/E2E suite.
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"

echo "==> checking version sync"
ver=$(tr -d '[:space:]' < VERSION)
lua_ver=$(sed -n 's/^local BASE = "\([^"]*\)"/\1/p' lua/hellion/version.lua)
cargo_ver=$(sed -n 's/^version = "\([^"]*\)"/\1/p' daemon/Cargo.toml | head -n 1)
if [ "$ver" != "$lua_ver" ] || [ "$ver" != "$cargo_ver" ]; then
  echo "FAIL version mismatch: VERSION=$ver lua=$lua_ver daemon/Cargo.toml=$cargo_ver" >&2
  exit 1
fi
echo "ok   version $ver"

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

run_step() {
  name=$1; shift
  if "$@" > "$tmp/$name.log" 2>&1; then
    echo 0 > "$tmp/$name.rc"
  else
    echo $? > "$tmp/$name.rc"
  fi
}

# Run independent layers in parallel: daemon (test + release build), engine, and rec.
run_step daemon sh -c 'cargo test --manifest-path daemon/Cargo.toml && cargo build --release --manifest-path daemon/Cargo.toml' &
pid_daemon=$!
run_step engine engine/tests/run.sh &
pid_engine=$!
run_step rec rec/tests/run.sh &
pid_rec=$!

# Start client suite as soon as daemon finishes building helliond (while engine/rec finish in parallel).
wait "$pid_daemon"
daemon_rc=$(cat "$tmp/daemon.rc")
if [ "$daemon_rc" = 0 ]; then
  run_step client tests/ui.sh &
  pid_client=$!
else
  echo "skipped (daemon failed)" > "$tmp/client.log"
  echo 1 > "$tmp/client.rc"
  pid_client=""
fi

wait "$pid_engine"
wait "$pid_rec"
[ -n "$pid_client" ] && wait "$pid_client"

bad=0
for name in daemon engine rec client; do
  rc=$(cat "$tmp/$name.rc")
  echo "==> $name (exit $rc)"
  cat "$tmp/$name.log"
  [ "$rc" = 0 ] || bad=1
done

if [ "$bad" -ne 0 ]; then
  echo "CHECKS FAILED" >&2
  exit 1
fi
echo "ALL CHECKS PASSED (v$ver)"

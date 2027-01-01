#!/bin/sh
# Full verification gate for the Hellion monorepo:
# version sync + daemon + engine + rec + client UI/E2E suites.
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

echo "==> daemon: cargo test + release build"
cargo test --manifest-path daemon/Cargo.toml
cargo build --release --manifest-path daemon/Cargo.toml

echo "==> engine: tests/run.sh"
engine/tests/run.sh

echo "==> rec: tests/run.sh"
rec/tests/run.sh

echo "==> client: tests/ui.sh"
tests/ui.sh

echo "ALL CHECKS PASSED (v$ver)"

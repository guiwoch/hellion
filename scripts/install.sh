#!/bin/sh
# Build and atomically install Hellion into ~/.local/share/hellion/install,
# linking hellion, helliond, and rec into ~/.local/bin.
#
# Env overrides (useful for dry-runs/packaging):
#   HELLION_INSTALL_DIR  default: ${XDG_DATA_HOME:-$HOME/.local/share}/hellion/install
#   HELLION_BIN_DIR      default: $HOME/.local/bin
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
xdg_data="${XDG_DATA_HOME:-$HOME/.local/share}"
install_dir="${HELLION_INSTALL_DIR:-$xdg_data/hellion/install}"
bin_dir="${HELLION_BIN_DIR:-$HOME/.local/bin}"

echo "==> building helliond (release)"
cargo build --release --manifest-path "$root/daemon/Cargo.toml"

ver=$(tr -d '[:space:]' < "$root/VERSION")
build_id="$ver"
if command -v git >/dev/null 2>&1 && git -C "$root" rev-parse --short=7 HEAD >/dev/null 2>&1; then
  sha=$(git -C "$root" rev-parse --short=7 HEAD)
  tag=$(git -C "$root" describe --tags --exact-match 2>/dev/null || true)
  dirty=""
  git -C "$root" diff --quiet --ignore-submodules HEAD 2>/dev/null || dirty="*"
  if [ "$tag" != "v$ver" ] || [ -n "$dirty" ]; then
    build_id="$ver+$sha$dirty"
  fi
fi

parent=$(dirname "$install_dir")
mkdir -p "$parent" "$bin_dir"
stage="${install_dir}.staging.$$"
old="${install_dir}.old.$$"
trap 'rm -rf "$stage"' EXIT

mkdir -p "$stage/bin" "$stage/engine" "$stage/rec"
cp "$root/bin/hellion" "$stage/bin/hellion"
cp "$root/daemon/target/release/helliond" "$stage/bin/helliond"
cp "$root/rec/bin/rec" "$stage/rec/rec"
chmod +x "$stage/bin/hellion" "$stage/bin/helliond" "$stage/rec/rec"

cp -R "$root/lua" "$stage/lua"
cp -R "$root/nvim" "$stage/nvim"
cp -R "$root/engine/lua" "$stage/engine/lua"
cp -R "$root/rec/lua" "$stage/rec/lua"
cp -R "$root/adapters" "$stage/adapters"
cp "$root/sessions.py" "$stage/sessions.py"
cp "$root/VERSION" "$stage/VERSION"
cp "$root/LICENSE" "$stage/LICENSE"
printf '%s\n' "$build_id" > "$stage/BUILD"

# Fix rec wrapper so it resolves rec/lua inside the installed tree.
cat > "$stage/bin/rec" <<'EOF'
#!/bin/sh
bin_dir=$(cd "$(dirname "$(readlink -f "$0")")" && pwd)
root=$(cd "$bin_dir/.." && pwd)
[ "$1" = start ] || exec nvim -l "$root/rec/lua/rec/cli.lua" "$@"
set -m
nvim -l "$root/rec/lua/rec/cli.lua" "$@" < /dev/null &
child=$!
trap 'kill -USR1 $child 2>/dev/null' INT TERM HUP
wait $child; code=$?
while kill -0 $child 2>/dev/null; do wait $child; code=$?; done
exit $code
EOF
chmod +x "$stage/bin/rec"

# Atomic directory swap (safe even while an older helliond binary is running).
if [ -e "$install_dir" ]; then
  mv "$install_dir" "$old"
fi
mv "$stage" "$install_dir"
rm -rf "$old"

ln -sfn "$install_dir/bin/hellion" "$bin_dir/hellion"
ln -sfn "$install_dir/bin/helliond" "$bin_dir/helliond"
ln -sfn "$install_dir/bin/rec" "$bin_dir/rec"

echo "Installed hellion v$build_id -> $install_dir"
echo "Linked: $bin_dir/hellion, $bin_dir/helliond, $bin_dir/rec"

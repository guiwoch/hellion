#!/bin/sh
# Bump version, update CHANGELOG.md, run full checks, commit, and tag vX.Y.Z.
# Never pushes automatically so you can inspect the commit and tag first.
#
# Usage:
#   scripts/release.sh X.Y.Z [--allow-branch] [--skip-check]
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"

if [ $# -lt 1 ]; then
  echo "Usage: scripts/release.sh X.Y.Z [--allow-branch] [--skip-check]" >&2
  exit 2
fi

ver="$1"; shift
allow_branch=0
skip_check=0
while [ $# -gt 0 ]; do
  case "$1" in
    --allow-branch) allow_branch=1; shift ;;
    --skip-check) skip_check=1; shift ;;
    *) echo "Unknown option: $1" >&2; exit 2 ;;
  esac
done

case "$ver" in
  [0-9]*.[0-9]*.[0-9]*) ;;
  *) echo "Version must be SemVer X.Y.Z, got: $ver" >&2; exit 2 ;;
esac

branch=$(git rev-parse --abbrev-ref HEAD)
if [ "$allow_branch" -eq 0 ] && [ "$branch" != "master" ]; then
  echo "Refusing to release from branch '$branch' (expected master; pass --allow-branch to override)" >&2
  exit 1
fi

if [ -n "$(git status --porcelain)" ]; then
  echo "Working tree is dirty. Commit or stash changes before releasing." >&2
  exit 1
fi

if git rev-parse "v$ver" >/dev/null 2>&1; then
  echo "Tag v$ver already exists." >&2
  exit 1
fi

printf '%s\n' "$ver" > VERSION
python3 - "$ver" <<'PY'
import pathlib, re, sys
ver = sys.argv[1]

p = pathlib.Path("lua/hellion/version.lua")
s, n = re.subn(r'local BASE = "[^"]+"', f'local BASE = "{ver}"', p.read_text(), count=1)
assert n == 1, "could not update lua/hellion/version.lua"
p.write_text(s)

c = pathlib.Path("daemon/Cargo.toml")
s, n = re.subn(r'(?m)^version = "[^"]+"$', f'version = "{ver}"', c.read_text(), count=1)
assert n == 1, "could not update daemon/Cargo.toml"
c.write_text(s)
PY

cargo check --manifest-path daemon/Cargo.toml

if [ "$skip_check" -eq 0 ]; then
  ./scripts/check.sh
fi

if command -v git-cliff >/dev/null 2>&1; then
  git-cliff --tag "v$ver" -o CHANGELOG.md
else
  python3 - "$ver" <<'PY'
import datetime, pathlib, re, subprocess, sys
ver = sys.argv[1]
today = datetime.date.today().isoformat()
prev = subprocess.run(["git", "describe", "--tags", "--abbrev=0"], capture_output=True, text=True).stdout.strip()
rng = f"{prev}..HEAD" if prev else "HEAD"
log = subprocess.run(["git", "log", rng, "--no-merges", "--pretty=format:%s (%h)"], capture_output=True, text=True).stdout.splitlines()

groups = {"Added": [], "Fixed": [], "Changed": [], "Performance": [], "Other": []}
pat = re.compile(r"^(feat|fix|perf|refactor|docs|chore|ci|test)(?:\(([^)]+)\))?:\s*(.+)$")
for line in log:
    if line.startswith("chore(release):"):
        continue
    m = pat.match(line)
    if not m:
        groups["Other"].append(line)
        continue
    kind, scope, msg = m.groups()
    bullet = f"**{scope}:** {msg}" if scope else msg
    if kind == "feat": groups["Added"].append(bullet)
    elif kind == "fix": groups["Fixed"].append(bullet)
    elif kind == "perf": groups["Performance"].append(bullet)
    elif kind in ("refactor", "docs"): groups["Changed"].append(bullet)
    else: groups["Other"].append(bullet)

section = [f"## [v{ver}] - {today}", ""]
for title in ("Added", "Fixed", "Performance", "Changed", "Other"):
    if groups[title]:
        section.append(f"### {title}")
        for item in groups[title]:
            section.append(f"- {item}")
        section.append("")

p = pathlib.Path("CHANGELOG.md")
existing = p.read_text() if p.exists() else "# Changelog\n\n"
header = "# Changelog\n\n"
body = existing[len(header):] if existing.startswith(header) else existing
p.write_text(header + "\n".join(section).rstrip() + "\n\n" + body.lstrip())
PY
fi

git add VERSION lua/hellion/version.lua daemon/Cargo.toml daemon/Cargo.lock CHANGELOG.md
git commit -m "chore(release): v$ver"
git tag -a "v$ver" -m "Release v$ver"

echo "Released v$ver locally."
echo "Review with: git show v$ver"
echo "Publish with: git push origin $branch --tags"

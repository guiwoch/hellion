#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# Run from inside Hellion (an agent's shell), the viewer under test would
# inherit the live session's variables: HELLION_SESSION_ID makes it try to load
# that session from the fake agent, and the refusal resets it mid-test.
while IFS= read -r v; do unset "$v"; done < <(compgen -e | grep -E '^(HELLION_|HERDR_|HC_)')
TMP="$(mktemp -d "${TMPDIR:-/tmp}/hellion-test.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

DRIVERS=(acp)
CASES=("$ROOT"/tests/cases/*.lua)
if [ $# -gt 0 ]; then
  CASES=()
  for name in "$@"; do
    CASES+=("$ROOT/tests/cases/${name%.lua}.lua")
  done
fi

failed=0
passed=0
# No case takes this long: past it, the case hangs and fails.
LIMIT=${CASE_TIMEOUT:-60}

for case_file in "${CASES[@]}"; do
  case_name="$(basename "$case_file" .lua)"
  for driver in "${DRIVERS[@]}"; do
    run_dir="$TMP/${driver}-${case_name}"
    fake_dir="$run_dir/fake"
    work_dir="$run_dir/work"
    state_dir="$run_dir/state"
    out_file="$run_dir/out.txt"
    mkdir -p "$fake_dir" "$work_dir" "$state_dir"

    cp "$ROOT"/tests/fake/* "$fake_dir/"
    chmod +x "$fake_dir/herdr" "$fake_dir/acp_agent.py" "$fake_dir/agy" "$fake_dir/wl-paste"
    echo "initial" > "$work_dir/a.txt"

    echo "=== [$driver] $case_name ==="
    set +e
    PATH="$fake_dir:$PATH" \
    HELLION_ROOT="$ROOT" \
    HELLION_FAKE="$fake_dir" \
    HELLION_AGENT="acp" \
    HELLION_ACP_CMD="python3 $fake_dir/acp_agent.py" \
    HELLION_ACP_LABEL="fake-acp" \
    HELLION_CWD="$work_dir" \
    HELLION_REWIND_LOG="$run_dir/rewind.log" \
    XDG_STATE_HOME="$state_dir" \
    XDG_CONFIG_HOME="$run_dir/config" \
    HT_OUT="$out_file" \
    timeout -k 5 "$LIMIT" \
      nvim --headless -u NONE --cmd "set columns=140 lines=40" -c "luafile $case_file" -c "cquit 3"
    # (a case quits nvim itself; it gets to cquit only when a Lua error stopped it)
    rc=$?
    set -e

    if [ -f "$out_file" ]; then
      cat "$out_file"
    fi
    if [ $rc -ne 0 ] || [ ! -f "$out_file" ] || grep -q '^FAIL ' "$out_file"; then
      why="exit $rc"
      if [ $rc -eq 124 ] || [ $rc -eq 137 ]; then why="timed out after ${LIMIT}s"; fi
      if [ $rc -eq 3 ]; then why="stopped by a Lua error, above"; fi
      echo ">>> FAILED: [$driver] $case_name ($why)"
      failed=$((failed + 1))
    else
      passed=$((passed + 1))
    fi
  done
done

echo ""
echo "Summary: $passed passed, $failed failed"

# With no case named, the end-to-end flows run too (tests/e2e.py runs them alone).
e2e=0
if [ $# -eq 0 ]; then
  echo ""
  "$ROOT/tests/e2e.py" || e2e=1
fi
[ $failed -eq 0 ] && [ $e2e -eq 0 ]

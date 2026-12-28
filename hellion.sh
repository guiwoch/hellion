#!/usr/bin/env bash
# The hellion command: a session launcher and the viewer, in your own nvim,
# driving a coding agent over the Agent Client Protocol (ACP).
set -euo pipefail

dir=$(dirname "$(readlink -f "$0")")

usage() {
  cat <<'EOF'
Usage:
  hellion                         Open the session launcher & resumer
  hellion <session-id|prefix>     Resume a session directly (auto-detects provider & folder)
  hellion -new [provider] [dir]   Start a new session directly (default: claude in $PWD; 'fake' for local playground)
  hellion --acp [provider] [dir]  Start ACP directly (or launcher if no provider given)
EOF
  exit 0
}

# No arguments: the full-screen session launcher.
mode=${1:---launch}

case "$mode" in
  -h|--help) usage ;;
  -new|--new|new)
    mode=--acp
    shift
    if [ $# -eq 0 ]; then set -- --acp claude "$PWD"
    elif [ -d "$1" ]; then set -- --acp claude "$1"
    else set -- --acp "$1" "${2:-$PWD}"; fi
    ;;
  --acp|--launch|--sessions) ;;
  -*)
    echo "hellion: unknown option '$mode' (try --help)" >&2
    exit 2
    ;;
  *)
    # Positional arg: directory -> launcher in that dir; else session id or prefix -> resume directly
    if [ -d "$mode" ]; then
      set -- --launch "$mode"
      mode=--launch
    else
      if found=$(python3 "$dir/sessions.py" find "$mode"); then
        IFS=$'\t' read -r f_prov f_cwd f_sid <<< "$found"
        export HELLION_SESSION_ID="$f_sid"
        set -- --acp "$f_prov" "$f_cwd"
        mode=--acp
      else
        rc=$?
        [ $rc -eq 2 ] && exit 2
        # Unknown ID (e.g. an agy session not yet cached): pass through to claude ACP in $PWD
        export HELLION_SESSION_ID="$mode"
        set -- --acp claude "$PWD"
        mode=--acp
      fi
    fi
    ;;
esac

if [ "$mode" = --acp ] || [ "$mode" = --launch ] || [ "$mode" = --sessions ]; then
  launch=0
  if [ "$mode" = --launch ] || [ "$mode" = --sessions ] || [ $# -lt 2 ]; then
    launch=1
    provider="claude"
    cwd=${2:-$PWD}
  else
    provider=${2:-claude}
    cwd=${3:-$PWD}
    if [ -d "$provider" ]; then cwd=$provider; provider=claude; launch=1; fi
  fi
  acp_cmd_for() {
    # HELLION_<PROVIDER>_CMD replaces a provider's command, as in hellion.lua.
    local override
    override="HELLION_$(printf '%s' "$1" | tr '[:lower:]' '[:upper:]')_CMD"
    if [ -n "${!override:-}" ]; then echo "${!override}"; return; fi
    case "$1" in
      agy)    echo "agy acp" ;;
      claude) echo "node $dir/adapters/claude/hellion-claude-acp.mjs" ;;
      codex)  echo "codex-acp" ;;
      fake)   echo "python3 $dir/tests/fake/acp_agent.py" ;;
      *)      echo "$1" ;;
    esac
  }
  # Exit 75: :HellionReload or switching provider/cwd from the session launcher.
  mkdir -p "${XDG_RUNTIME_DIR:-/tmp}/hellion"
  export HELLION_RESUME=${XDG_RUNTIME_DIR:-/tmp}/hellion/resume.$$
  sid=${HELLION_SESSION_ID:-}
  while :; do
    if [ -f "$HELLION_RESUME.target" ]; then
      { IFS= read -r provider; IFS= read -r cwd; IFS= read -r sid || true; } < "$HELLION_RESUME.target"
      rm -f "$HELLION_RESUME.target" "$HELLION_RESUME.sid"
      launch=0
    elif [ -f "$HELLION_RESUME.sid" ]; then
      sid=$(cat "$HELLION_RESUME.sid")
      rm -f "$HELLION_RESUME.sid"
      launch=0
    fi
    acp_cmd=$(acp_cmd_for "$provider")
    HELLION_LAUNCH=$launch HELLION_AGENT=acp HELLION_ACP_CMD=$acp_cmd HELLION_ACP_LABEL=$provider \
      HELLION_SESSION_ID=$sid HELLION_CWD=$cwd HELLION_ROOT=$dir \
      nvim -n -c "luafile $dir/hellion.lua" hellion || rc=$?
    [ "${rc:-0}" -eq 75 ] || break
    rc=0
  done
  rm -f "$HELLION_RESUME" "$HELLION_RESUME.sid" "$HELLION_RESUME.target" "$HELLION_RESUME.settings"
  exit 0
fi

#!/usr/bin/env python3
"""Hellion session indexer and metadata store (pins, parks, aliases).

Commands:
  sessions.py list                   JSON index of Claude sessions + state
  sessions.py agy                    JSON list of agy sessions via `agy acp` session/list
  sessions.py set <provider> <id>    Update pin/park/alias/cwd in sessions.json
  sessions.py title <provider> <id>  JSON {alias, title} of one session, for the tab's name
"""
import argparse
import fcntl
import glob
import json
import os
import re
import selectors
import subprocess
import sys
import tempfile
import time
from typing import Any


def state_path() -> str:
    override = os.environ.get("HELLION_SESSIONS_STATE")
    if override:
        return override
    base = os.environ.get("XDG_STATE_HOME") or os.path.expanduser("~/.local/state")
    return os.path.join(base, "hellion", "sessions.json")


def load_state() -> dict[str, Any]:
    path = state_path()
    try:
        with open(path, "r", encoding="utf-8") as f:
            data = json.load(f)
            if isinstance(data, dict):
                data.setdefault("sessions", {})
                return data
    except (OSError, json.JSONDecodeError):
        pass
    return {"sessions": {}}


def save_state(data: dict[str, Any]) -> None:
    path = os.path.abspath(state_path())
    parent = os.path.dirname(path)
    os.makedirs(parent, exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=parent, prefix=".sessions.", suffix=".tmp")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            json.dump(data, f, indent=2, ensure_ascii=False)
        os.replace(tmp, path)
    except Exception:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise


TAG_RE = re.compile(r"<[^>]+>")


def clean_preview(text: str) -> str:
    text = TAG_RE.sub(" ", text or "")
    text = " ".join(text.split())
    return text[:120]


def extract_text(content: Any) -> str:
    if isinstance(content, str):
        return content
    if isinstance(content, list):
        parts = []
        for p in content:
            if isinstance(p, dict) and p.get("type") == "text":
                parts.append(p.get("text", ""))
        return "\n".join(parts)
    return ""


def scan_claude_file(path: str) -> dict[str, Any] | None:
    try:
        st = os.stat(path)
    except OSError:
        return None
    if st.st_size < 10:
        return None

    sid = os.path.splitext(os.path.basename(path))[0]
    cwd = ""
    branch = ""
    first_prompt = ""
    custom_title = ""
    ai_title = ""
    last_prompt = ""

    def inspect_lines(lines: list[str], from_head: bool) -> None:
        nonlocal cwd, branch, first_prompt, custom_title, ai_title, last_prompt
        for raw in lines:
            raw = raw.strip()
            if not raw or not raw.startswith("{"):
                continue
            try:
                rec = json.loads(raw)
            except json.JSONDecodeError:
                continue
            if not cwd and isinstance(rec.get("cwd"), str) and rec["cwd"]:
                cwd = rec["cwd"]
            if isinstance(rec.get("gitBranch"), str) and rec["gitBranch"]:
                branch = rec["gitBranch"]  # (the last one wins)
            rtype = rec.get("type")
            if rtype == "custom-title" and rec.get("customTitle"):
                custom_title = str(rec["customTitle"]).strip()
            elif rtype == "ai-title" and rec.get("aiTitle"):
                ai_title = str(rec["aiTitle"]).strip()
            elif rtype == "last-prompt" and rec.get("lastPrompt"):
                last_prompt = clean_preview(str(rec["lastPrompt"]))
            elif from_head and not first_prompt and rtype == "user":
                if rec.get("isMeta") or rec.get("isCompactSummary"):
                    continue
                txt = extract_text((rec.get("message") or {}).get("content"))
                if txt and not txt.lstrip().startswith(("<local-command", "<task-notification", "<system-reminder")):
                    first_prompt = clean_preview(txt)

    try:
        with open(path, "rb") as f:
            head = f.read(32768).decode("utf-8", errors="ignore").splitlines()
            inspect_lines(head, from_head=True)
            if st.st_size > 32768:
                f.seek(max(0, st.st_size - 32768))
                raw_tail = f.read(32768).decode("utf-8", errors="ignore").splitlines()
                tail = raw_tail[1:] if len(raw_tail) > 1 else raw_tail
                inspect_lines(tail, from_head=False)
    except OSError:
        return None

    title = custom_title or ai_title or first_prompt or last_prompt
    if not title:
        return None

    return {
        "id": sid,
        "provider": "claude",
        "cwd": cwd or os.path.expanduser("~"),
        "title": title,
        "preview": last_prompt if last_prompt and last_prompt != title else first_prompt,
        "mtime": int(st.st_mtime),
        "size": st.st_size,
        # Claude writes HEAD outside a repository, and on a detached one
        "branch": "" if branch == "HEAD" else branch,
        "path": path,
    }


def list_claude_sessions() -> list[dict[str, Any]]:
    env_dirs = os.environ.get("HELLION_CLAUDE_DIRS")
    if env_dirs is not None:
        roots = [d for d in env_dirs.split(os.pathsep) if d]
    else:
        # every Claude account: ~/.claude, and ~/.claude-<name> for others
        roots = [os.path.expanduser("~/.claude/projects")] + sorted(
            glob.glob(os.path.expanduser("~/.claude-*/projects")))
    seen_real: set[str] = set()
    out: list[dict[str, Any]] = []
    for root in roots:
        if not os.path.isdir(root):
            continue
        for path in glob.glob(os.path.join(root, "*", "*.jsonl")):
            real = os.path.realpath(path)
            if real in seen_real:
                continue
            seen_real.add(real)
            item = scan_claude_file(real)
            if item:
                out.append(item)
    return out


def parse_iso_mtime(ts: str | None) -> int:
    if not ts or not isinstance(ts, str):
        return 0
    try:
        from datetime import datetime
        dt = datetime.fromisoformat(ts.replace("Z", "+00:00"))
        return int(dt.timestamp())
    except Exception:
        return 0


def agy_size(sid: str) -> int:
    """Bytes of an agy conversation: one database each (ACP doesn't say)."""
    root = os.environ.get("HELLION_AGY_DIR") or os.path.expanduser("~/.gemini/antigravity-cli/conversations")
    try:
        return os.stat(os.path.join(root, os.path.basename(sid) + ".db")).st_size
    except OSError:
        return 0


def list_agy_sessions() -> list[dict[str, Any]]:
    cmd = os.environ.get("HELLION_AGY_CMD", "agy acp").split()
    try:
        proc = subprocess.Popen(
            cmd,
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            text=True,
        )
    except OSError:
        return []

    def rpc(mid: int, method: str, params: dict[str, Any], timeout: float = 15.0) -> dict[str, Any] | None:
        assert proc.stdin and proc.stdout
        proc.stdin.write(json.dumps({"jsonrpc": "2.0", "id": mid, "method": method, "params": params}) + "\n")
        proc.stdin.flush()
        sel = selectors.DefaultSelector()
        sel.register(proc.stdout, selectors.EVENT_READ)
        deadline = time.monotonic() + timeout
        try:
            while True:
                left = deadline - time.monotonic()
                if left <= 0:
                    return None
                if not sel.select(left):
                    return None
                line = proc.stdout.readline()
                if not line:
                    return None
                try:
                    msg = json.loads(line)
                except json.JSONDecodeError:
                    continue
                if isinstance(msg, dict) and msg.get("id") == mid:
                    return msg
        finally:
            sel.close()

    try:
        init = rpc(1, "initialize", {
            "protocolVersion": 1,
            "clientCapabilities": {},
            "clientInfo": {"name": "hellion-sessions", "version": "0.1.0"},
        })
        if not init or "error" in init:
            return []
        res = rpc(2, "session/list", {})
        if not res or "error" in res:
            return []
        raw = (res.get("result") or {}).get("sessions") or []
        out = []
        for s in raw:
            sid = s.get("sessionId") or s.get("id")
            if not sid:
                continue
            out.append({
                "id": sid,
                "provider": "agy",
                "cwd": s.get("cwd") or os.path.expanduser("~"),
                "title": clean_preview(s.get("title") or sid),
                "preview": "",
                "mtime": parse_iso_mtime(s.get("updatedAt")),
                "size": agy_size(str(sid)),
            })
        return out
    except Exception:
        return []
    finally:
        try:
            proc.terminate()
            proc.wait(timeout=1)
        except Exception:
            try:
                proc.kill()
            except Exception:
                pass


def key_for(provider: str, sid: str) -> str:
    return f"{provider}:{sid}"


def cmd_list() -> None:
    state = load_state()
    meta_map: dict[str, dict[str, Any]] = state.get("sessions") or {}
    sessions = list_claude_sessions()
    seen_keys = {key_for(s["provider"], s["id"]) for s in sessions}

    # Include any non-claude sessions that the user pinned/parked/renamed
    for k, m in meta_map.items():
        if k in seen_keys or ":" not in k:
            continue
        prov, sid = k.split(":", 1)
        if prov == "claude":
            continue
        sessions.append({
            "id": sid,
            "provider": prov,
            "cwd": m.get("cwd") or os.path.expanduser("~"),
            "title": m.get("title") or m.get("alias") or sid,
            "preview": "",
            "mtime": int(m.get("mtime") or 0),
            "size": agy_size(sid) if prov == "agy" else 0,
        })

    for s in sessions:
        m = meta_map.get(key_for(s["provider"], s["id"])) or {}
        s["pinned"] = bool(m.get("pinned"))
        s["parked"] = bool(m.get("parked"))
        s["alias"] = m.get("alias") or ""

    sessions.sort(key=lambda x: x.get("mtime") or 0, reverse=True)
    json.dump({"sessions": sessions}, sys.stdout, ensure_ascii=False)


def cmd_set(args: argparse.Namespace) -> None:
    path = os.path.abspath(state_path())
    os.makedirs(os.path.dirname(path), exist_ok=True)
    lock_path = path + ".lock"
    with open(lock_path, "a+", encoding="utf-8") as lockf:
        fcntl.flock(lockf.fileno(), fcntl.LOCK_EX)
        state = load_state()
        k = key_for(args.provider, args.id)
        entry = dict(state["sessions"].get(k) or {})
        if args.pin is not None:
            entry["pinned"] = args.pin == "1"
            if entry["pinned"]:
                entry["parked"] = False
        if args.park is not None:
            entry["parked"] = args.park == "1"
            if entry["parked"]:
                entry["pinned"] = False
        if args.alias is not None:
            alias = args.alias.strip()
            if alias:
                entry["alias"] = alias
            else:
                entry.pop("alias", None)
        if args.cwd is not None and args.cwd.strip():
            entry["cwd"] = args.cwd.strip()
        if args.title is not None and args.title.strip():
            entry["title"] = args.title.strip()
        if args.mtime is not None:
            entry["mtime"] = int(args.mtime)

        # Prune completely empty metadata entries
        if not any(entry.get(f) for f in ("pinned", "parked", "alias")):
            state["sessions"].pop(k, None)
        else:
            state["sessions"][k] = entry

        save_state(state)
    json.dump(entry, sys.stdout, ensure_ascii=False)


def cmd_find(query: str) -> None:
    state = load_state()
    meta_map: dict[str, dict[str, Any]] = state.get("sessions") or {}
    sessions = list_claude_sessions()
    seen_keys = {key_for(s["provider"], s["id"]) for s in sessions}
    for k, m in meta_map.items():
        if k in seen_keys or ":" not in k:
            continue
        prov, sid = k.split(":", 1)
        if prov == "claude":
            continue
        sessions.append({
            "id": sid,
            "provider": prov,
            "cwd": m.get("cwd") or os.path.expanduser("~"),
            "title": m.get("title") or m.get("alias") or sid,
            "mtime": int(m.get("mtime") or 0),
        })

    q = query.strip()
    exact = [s for s in sessions if s["id"] == q]
    matches = exact or [s for s in sessions if s["id"].startswith(q)]
    if len(matches) == 1:
        s = matches[0]
        print(f"{s['provider']}\t{s['cwd']}\t{s['id']}")
        return
    if len(matches) > 1:
        sys.stderr.write(f"Ambiguous session prefix '{q}' ({len(matches)} matches)\n")
        sys.exit(2)
    sys.exit(1)


def cmd_title(provider: str, sid: str) -> None:
    m = (load_state().get("sessions") or {}).get(key_for(provider, sid)) or {}
    title = m.get("title") or ""
    if provider == "claude":
        roots = os.environ.get("HELLION_CLAUDE_DIRS")
        roots = [d for d in roots.split(os.pathsep) if d] if roots is not None else (
            [os.path.expanduser("~/.claude/projects")] + glob.glob(os.path.expanduser("~/.claude-*/projects")))
        safe_sid = glob.escape(os.path.basename(sid))
        for root in roots:
            files = glob.glob(os.path.join(root, "*", safe_sid + ".jsonl"))
            item = scan_claude_file(os.path.realpath(files[0])) if files else None
            if item:
                title = item["title"]
                break
    json.dump({"alias": m.get("alias") or "", "title": title}, sys.stdout, ensure_ascii=False)


def main() -> None:
    ap = argparse.ArgumentParser()
    sub = ap.add_subparsers(dest="cmd", required=True)
    sub.add_parser("list")
    sub.add_parser("agy")
    fp = sub.add_parser("find")
    fp.add_argument("query")
    tp = sub.add_parser("title")
    tp.add_argument("provider")
    tp.add_argument("id")
    sp = sub.add_parser("set")
    sp.add_argument("provider")
    sp.add_argument("id")
    sp.add_argument("--pin", choices=["0", "1"])
    sp.add_argument("--park", choices=["0", "1"])
    sp.add_argument("--alias")
    sp.add_argument("--cwd")
    sp.add_argument("--title")
    sp.add_argument("--mtime", type=int)

    args = ap.parse_args()
    if args.cmd == "list":
        cmd_list()
    elif args.cmd == "agy":
        json.dump(list_agy_sessions(), sys.stdout, ensure_ascii=False)
    elif args.cmd == "find":
        cmd_find(args.query)
    elif args.cmd == "title":
        cmd_title(args.provider, args.id)
    elif args.cmd == "set":
        cmd_set(args)


if __name__ == "__main__":
    main()

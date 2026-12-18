#!/usr/bin/env python3
"""End-to-end tests: the real `hellion` command in a terminal, driven by keys.

Each flow starts hellion.sh in its own tmux server, with a clean environment,
an empty nvim config and the fake ACP agent standing in for Claude
(HELLION_CLAUDE_CMD). It sends keys as a user would and waits for text on the
screen. A flow fails when the text does not show up in time, when an nvim
error appears on screen, or when nvim's message history holds one (read over
the socket nvim listens on); the screen is printed on failure.

Usage: tests/e2e.py [flow ...]   (default: every flow)
"""
import json, os, re, shutil, subprocess, sys, tempfile, time, traceback

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ERROR_RE = re.compile(r"E\d+:|Error executing|stack traceback|Press ENTER")


class Fail(Exception):
    pass


class Term:
    def __init__(self, name, args_for, env_for=None):
        self.dir = tempfile.mkdtemp(prefix="hellion-e2e-%s." % name)
        d = lambda *p: os.path.join(self.dir, *p)
        for sub in ("home", "config", "data", "state", "runtime", "fake", "work", "work/sub", "claude/proj"):
            os.makedirs(d(sub), exist_ok=True)
        os.chmod(d("runtime"), 0o700)
        for f in os.listdir(os.path.join(ROOT, "tests/fake")):
            shutil.copy(os.path.join(ROOT, "tests/fake", f), d("fake", f))
        os.chmod(d("fake/herdr"), 0o755)
        with open(d("work/a.txt"), "w") as f:
            f.write("initial\n")
        with open(d("work/sub/a.txt"), "w") as f:
            f.write("initial\n")
        # One earlier Claude session in the work folder, for the launcher to list.
        with open(d("claude/proj/sess-old.jsonl"), "w") as f:
            f.write(json.dumps({"type": "user", "uuid": "u1", "cwd": d("work"),
                                "message": {"role": "user", "content": "An earlier question"}}) + "\n")
            f.write(json.dumps({"type": "ai-title", "aiTitle": "Earlier work"}) + "\n")
        self.work = d("work")
        self.sock = d("nvim.sock")
        env = {
            "HOME": d("home"), "PATH": d("fake") + ":" + os.environ["PATH"],
            "TERM": "tmux-256color", "LANG": os.environ.get("LANG", "C.UTF-8"),
            "XDG_CONFIG_HOME": d("config"), "XDG_DATA_HOME": d("data"),
            "XDG_STATE_HOME": d("state"), "XDG_RUNTIME_DIR": d("runtime"),
            "HELLION_FAKE": d("fake"),
            "HELLION_CLAUDE_CMD": "python3 " + d("fake/acp_agent.py"),
            "HELLION_CLAUDE_DIRS": d("claude"),
            "HELLION_NO_AGY": "1",
            "NVIM_LISTEN_ADDRESS": self.sock,
        }
        if env_for:
            env.update(env_for(self, d))
        cmd = ["env", "-i"] + ["%s=%s" % kv for kv in env.items()] + [os.path.join(ROOT, "hellion.sh")] + args_for(self)
        self.server = d("tmux.sock")
        self.tmux("new-session", "-d", "-x", "140", "-y", "40", "-c", self.work, subprocess.list2cmdline(cmd))
        self.tmux("set-option", "-g", "remain-on-exit", "on")

    def tmux(self, *args):
        return subprocess.run(["tmux", "-S", self.server, "-f", "/dev/null", *args],
                              capture_output=True, text=True).stdout

    def screen(self):
        return self.tmux("capture-pane", "-p", "-J")

    def keys(self, *keys):
        self.tmux("send-keys", *keys)

    def type(self, text):
        self.tmux("send-keys", "-l", text)

    def nvim(self, expr):
        # nvim blocked at a hit-enter prompt does not answer; the screen shows why.
        try:
            r = subprocess.run(["nvim", "--headless", "--server", self.sock, "--remote-expr", expr],
                               capture_output=True, text=True, timeout=2)
            return r.stdout
        except subprocess.TimeoutExpired:
            return ""

    def check_errors(self):
        m = ERROR_RE.search(self.screen())
        if m:
            raise Fail("nvim error on screen: " + m.group(0))
        if os.path.exists(self.sock):
            msgs = self.nvim("v:errmsg") + "\n" + self.nvim("execute('messages')")
            for line in msgs.splitlines():
                if ERROR_RE.search(line) or line.startswith("Error"):
                    raise Fail("nvim error in messages: " + line)

    def wait(self, text, timeout=8):
        end = time.time() + timeout
        while time.time() < end:
            self.check_errors()
            if text in self.screen():
                return
            time.sleep(0.1)
        raise Fail("timeout (%ss) waiting for %r" % (timeout, text))

    def acp_log(self):
        path = os.path.join(self.dir, "fake/acp.log")
        if not os.path.exists(path):
            return []
        return [json.loads(l) for l in open(path) if l.strip()]

    def close(self, keep):
        self.tmux("kill-server")
        # nvim writes its shada as it exits; let it finish before removing the folder.
        end = time.time() + 3
        while os.path.exists(self.sock) and time.time() < end:
            time.sleep(0.05)
        if not keep:
            shutil.rmtree(self.dir, ignore_errors=True)


# --- Flows -----------------------------------------------------------------

def flow_new_session(t):
    """`hellion -new <dir>` opens a session and a message gets an answer."""
    t.wait("Opus medium")  # the fake agent's model, once connected
    send(t, "hello from e2e")
    assert_(open(os.path.join(t.work, "a.txt")).read() == "agent turn 1\n", "a.txt not edited by the agent")
    assert_(any(e["method"] == "session/new" for e in t.acp_log()), "no session/new sent")

flow_new_session.args = lambda t: ["-new", t.work]


def flow_launcher_resume(t):
    """The launcher lists an earlier session; <CR> on it resumes it."""
    t.wait("Earlier work")
    t.keys(":call search('Earlier work')", "Enter")
    t.keys("Enter")
    t.wait("An earlier answer.")
    loads = [e for e in t.acp_log() if e["method"] == "session/load"]
    assert_(loads and loads[0]["params"]["sessionId"] == "sess-old", "sess-old not loaded: %r" % loads)
    send(t, "and another")

flow_launcher_resume.args = lambda t: [t.work]


def flow_launcher_new(t):
    """The launcher's n starts a new Claude session in the folder given."""
    t.wait("Earlier work")
    t.keys("n")
    t.wait("Claude Code via ACP")
    t.keys("1")
    t.wait("Folder (claude)")
    t.keys("Enter")
    t.wait("Area (optional)")
    t.keys("Enter")
    t.wait("Opus medium")
    send(t, "hello from the launcher")
    assert_(any(e["method"] == "session/new" for e in t.acp_log()), "no session/new sent")

flow_launcher_new.args = lambda t: [t.work]


def flow_hot_reload_agy(t):
    """Hot reload keeps provider (agy) and cwd chosen in the launcher, never falling back to claude."""
    t.wait("Earlier work")
    t.keys("n")
    t.wait("Antigravity via ACP")
    t.keys("2")
    t.wait("Folder (agy)")
    t.type("/sub")
    t.keys("Enter")
    t.wait("Area (optional)")
    t.keys("Enter")
    t.wait("Opus medium")
    send(t, "hello on agy")
    t.keys(":HellionReload", "Enter")
    t.wait("An earlier answer.")
    assert_(not os.path.exists(os.path.join(t.dir, "fake/claude.called")),
            "hot reload fell back to claude instead of keeping agy")
    loads = [e for e in t.acp_log() if e["method"] == "session/load"]
    assert_(loads and loads[-1]["params"]["sessionId"] == "fake-1", "did not reload agy session fake-1: %r" % loads)
    assert_(loads[-1]["params"]["cwd"] == os.path.join(t.work, "sub"),
            "hot reload lost cwd: %r" % loads[-1]["params"]["cwd"])

flow_hot_reload_agy.args = lambda t: [t.work]
flow_hot_reload_agy.env = lambda t, d: {
    "HELLION_AGY_CMD": "python3 " + d("fake/acp_agent.py"),
    "HELLION_CLAUDE_CMD": "sh -c 'echo called > " + d("fake/claude.called") + "; exit 1'",
}


def send(t, text):
    """Write a message from the transcript (where focus starts) and send it."""
    t.keys("i")
    t.type(text)
    t.keys("C-s")
    t.wait(text)
    sent = [e for e in t.acp_log() if e["method"] == "session/prompt"]
    t.wait("Edited a.txt (turn %d)." % len(sent))
    got = sent[-1]["params"]["prompt"][0].get("text", "") if sent else ""
    assert_(text in got, "sent %r, the agent got %r" % (text, got))


def assert_(cond, msg):
    if not cond:
        raise Fail(msg)


def flow_tree_cursor(t):
    """In an open group of tool calls: a blank row keeps the cursor after the
    guide; h hides the real cursor and draws it on the lit guide; za folds the
    group with the real cursor back; l reopens it, the cursor where it was."""
    t.wait("Opus medium")
    send(t, "notes please")
    t.keys("Escape")
    t.keys("C-w", "k")
    t.keys("/tool calls", "Enter")
    t.keys("z", "a")
    t.wait("Background task finished.")
    t.keys("j", "j")  # the call, then the blank row before the inline task
    time.sleep(0.3)

    def at():
        x, y = (int(v) for v in t.tmux("display", "-p", "#{cursor_x},#{cursor_y}").split(","))
        return x, y, t.tmux("capture-pane", "-p", "-e").splitlines()[y]

    x, y, line = at()
    assert_(line.strip() == "┊", "expected the blank row of the group, got %r" % line)
    assert_(x == line.index("┊") + 2, "the cursor should be after the guide on a blank row: x=%d in %r" % (x, line))
    t.keys("h")
    time.sleep(0.3)
    x2, y2, line = at()
    assert_(y2 == y, "h should not move the cursor off its row")
    assert_("HellionHiddenCursor" in t.nvim("&guicursor"), "h should hide the real cursor")
    assert_("\x1b[1;7m┊" in line, "h should draw the cursor on the guide: %r" % line)
    t.keys("z", "a")
    time.sleep(0.3)
    _, _, line = at()
    assert_("▸" in line, "za should fold the group, the cursor on its row: %r" % line)
    assert_("HellionHiddenCursor" not in t.nvim("&guicursor"), "on the group's row the real cursor shows")
    t.keys("l")
    time.sleep(0.3)
    x3, y3, line = at()
    assert_((x3, y3) == (x, y), "l should put the cursor back: %r, was %r" % ((x3, y3), (x, y)))
    assert_("HellionHiddenCursor" not in t.nvim("&guicursor"), "the real cursor is back")

flow_tree_cursor.args = lambda t: ["-new", t.work]


FLOWS = {n[5:]: f for n, f in globals().items() if n.startswith("flow_")}


def main():
    names = sys.argv[1:] or list(FLOWS)
    passed = failed = 0
    for name in names:
        flow = FLOWS[name]
        print("=== [e2e] %s ===" % name, flush=True)
        t = Term(name, flow.args, getattr(flow, "env", None))
        ok = False
        try:
            flow(t)
            t.check_errors()
            ok = True
        except Exception as e:
            print("FAIL %s: %s" % (name, e if isinstance(e, Fail) else traceback.format_exc()))
            print("--- screen ---\n" + t.screen().rstrip() + "\n--------------")
            print("kept: " + t.dir)
        finally:
            t.close(keep=not ok)
        if ok:
            print("PASS e2e: " + flow.__doc__.strip())
            passed += 1
        else:
            failed += 1
    print("\nE2E summary: %d passed, %d failed" % (passed, failed))
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()

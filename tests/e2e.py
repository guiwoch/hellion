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


def flow_gutter_widens(t):
    """Your messages stay whole when the columns left of the text widen
    (line numbers past 99, a sign column) with the window's size the same."""
    t.wait("Opus medium")
    send(t, "a message as wide as the window")
    t.wait("✓ done")
    time.sleep(1)  # the turn's own last redraws would hide the bug
    win = "bufwinid('Hellion transcript')"
    wrapped = ("len(filter(range(0, line('$', %s) - 1), {_, l -> nvim_win_text_height(%s, "
               "{'start_row': l, 'end_row': l}).all > 1}))" % (win, win))
    assert_(t.nvim(wrapped).strip() == "0", "rows wrap before: %r" % t.nvim(wrapped))
    off = "getwininfo(%s)[0].textoff" % win
    before = int(t.nvim(off))
    t.nvim("setwinvar(%s, '&signcolumn', 'yes:2')" % win)
    end = time.time() + 5
    while time.time() < end and (int(t.nvim(off)) == before or t.nvim(wrapped).strip() != "0"):
        time.sleep(0.1)
    assert_(int(t.nvim(off)) > before, "the sign column did not widen")
    assert_(t.nvim(wrapped).strip() == "0", "rows wrap: %r" % t.nvim(wrapped))

flow_gutter_widens.args = lambda t: ["-new", t.work]


def flow_message_padding(t):
    """On the blank rows of your message the cursor is in the text's column,
    not on the bar, and the band keeps its width."""
    t.wait("Opus medium")
    send(t, "a padded message")
    t.wait("✓ done")
    t.keys("Escape")
    t.keys("C-w", "k")
    t.keys("/a padded", "Enter", "0")
    time.sleep(0.3)
    at = lambda: [int(v) for v in t.tmux("display", "-p", "#{cursor_x},#{cursor_y}").split(",")]
    x, y = at()
    assert_(t.screen().splitlines()[y].find("a padded") == x, "the cursor should start on the message")
    cols = int(t.nvim("virtcol('$')"))
    for key, row in (("j", y + 1), ("k", y), ("k", y - 1)):
        t.keys(key)
        time.sleep(0.3)
        assert_(at() == [x, row], "after %s the cursor is at %r, not %r" % (key, at(), [x, row]))
        assert_(int(t.nvim("virtcol('$')")) == cols, "the band's width changed on row %d" % row)
    t.keys("j", "j", "j")  # past the message: the blank row before the answer
    time.sleep(0.3)
    assert_(at() == [x, y + 2], "after the message the cursor is at %r, not %r" % (at(), [x, y + 2]))

flow_message_padding.args = lambda t: ["-new", t.work]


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
    """The launcher starts on New session: <CR> and an agent start one, no
    folder or area asked, in the folder Hellion was started in."""
    t.wait("Earlier work")
    t.keys("Enter")
    t.wait("Claude Code via ACP")
    t.keys("1")
    t.wait("Opus medium")
    send(t, "hello from the launcher")
    new = [e for e in t.acp_log() if e["method"] == "session/new"]
    assert_(new and os.path.realpath(new[0]["params"]["cwd"]) == os.path.realpath(t.work), "not in the work folder: %r" % new)

flow_launcher_new.args = lambda t: [t.work]


def flow_hot_reload_agy(t):
    """Hot reload keeps provider (agy) and cwd chosen in the launcher, never falling back to claude."""
    t.wait("Earlier work")
    t.keys("n")
    t.wait("Antigravity via ACP")
    t.keys("2")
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

flow_hot_reload_agy.args = lambda t: [os.path.join(t.work, "sub")]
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
    t.keys("/▸ work ·", "Enter")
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


def flow_compose_wrap(t):
    """Typing across the box's right edge never scrolls the text away: when it
    ends exactly at the edge, the box already has the row the cursor goes to."""
    t.wait("Opus medium")
    t.keys("i")
    t.type("FIRST ")
    t.wait("FIRST")
    width = 140 - 2  # the prompt column
    for word in ("abcdefg ", "x"):  # wrapping at words, then inside one long word
        text = "FIRST " + (word * width)[:width * 2 + 2 - 6]
        for i in range(7, len(text) + 1):
            t.type(text[i - 1])
            if min(i % width, -i % width) > 9:
                continue  # look only around the edges
            end = time.time() + 3
            while t.nvim("getline('.')") != text[:i] and time.time() < end:
                time.sleep(0.02)
            time.sleep(0.05)
            screen = t.screen()
            assert_("FIRST" in screen and "<<" not in screen, "text scrolled away at %d characters:\n%s" % (i, screen))
        # Backspace over the edge: the box shrinks back, the text still whole.
        for _ in range(len(text) - 6):
            t.keys("BSpace")
        time.sleep(0.3)
        assert_(t.nvim("winheight(0)").strip() == "1", "the box did not shrink back")

    # A word that ends exactly at the edge is on the next row already, with the
    # cursor after it, where its next character leaves it.
    t.keys("C-u")
    t.type("FIRST " + "abcdefg " * 15 + "vwxyz" + "abcdefg")
    for ch in ("", "h"):
        t.type(ch)
        time.sleep(0.3)
        rows = [l.strip() for l in t.tmux("capture-pane", "-p").splitlines()]
        assert_("vwxyzabcdefg" + ch in rows, "the word is not whole on its own row:\n" + t.screen())
        x = int(t.tmux("display", "-p", "#{cursor_x}"))
        assert_(x == 2 + len("vwxyzabcdefg" + ch), "the cursor is not after the word: x=%d" % x)
        assert_(t.nvim("winheight(0)").strip() == "2", "the box should have two rows")
    t.keys("BSpace", "BSpace")
    time.sleep(0.3)
    assert_(t.nvim("winheight(0)").strip() == "1", "the word should fit on the first row again")

flow_compose_wrap.args = lambda t: ["-new", t.work]


def two_accounts(t, d):
    """~/.claude and ~/.claude-work in the test home; the Claude command logs
    the CLAUDE_CONFIG_DIR each agent starts with."""
    os.makedirs(d("home/.claude"), exist_ok=True)
    os.makedirs(d("home/.claude-work"), exist_ok=True)
    with open(d("fake/acct_agent.sh"), "w") as f:
        f.write('echo "$CLAUDE_CONFIG_DIR" >> "%s"\nexec python3 "%s"\n' % (d("fake/acct.log"), d("fake/acp_agent.py")))
    return {"HELLION_CLAUDE_CMD": "sh " + d("fake/acct_agent.sh")}


def acct_starts(t, n, timeout=8):
    """The CLAUDE_CONFIG_DIR of each agent start, once there are n."""
    path = os.path.join(t.dir, "fake/acct.log")
    end = time.time() + timeout
    while time.time() < end:
        log = open(path).read().splitlines() if os.path.exists(path) else []
        if len(log) >= n:
            return log
        time.sleep(0.1)
    raise Fail("timeout waiting for agent start %d, log: %r" % (n, log))


def flow_launcher_account(t):
    """The launcher asks which Claude account for a new session; hot reload
    keeps it; /account default restarts the agent on the default one."""
    work_dir = os.path.join(t.dir, "home/.claude-work")
    t.wait("Earlier work")
    t.keys("n")
    t.wait("Claude Code via ACP")
    t.keys("1")
    t.wait("Account (claude):")
    t.keys("2")
    t.wait("Opus medium")
    assert_(acct_starts(t, 1)[-1] == work_dir, "agent not started on work: %r" % acct_starts(t, 1))
    send(t, "hello on work")
    t.keys("Escape")
    t.keys(":HellionReload", "Enter")
    assert_(acct_starts(t, 2)[-1] == work_dir, "hot reload lost the account: %r" % acct_starts(t, 2))
    t.wait("An earlier answer.")  # the fake agent replays a fixed history
    t.keys("i")
    t.type("/account default")
    t.keys("C-s")
    assert_(acct_starts(t, 3)[-1] == "", "/account default kept CLAUDE_CONFIG_DIR: %r" % acct_starts(t, 3))

flow_launcher_account.args = lambda t: [t.work]
flow_launcher_account.env = two_accounts


def flow_account_flag(t):
    """`hellion -a work` starts the agent on ~/.claude-work."""
    t.wait("Opus medium")
    assert_(acct_starts(t, 1)[-1] == os.path.join(t.dir, "home/.claude-work"), "-a work ignored")

flow_account_flag.args = lambda t: ["-a", "work", "-new", t.work]
flow_account_flag.env = two_accounts


def flow_account_flag_unknown(t):
    """`hellion -a NAME` with no such account stops and says so."""
    end = time.time() + 8
    while time.time() < end and t.tmux("display", "-p", "#{pane_dead}").strip() != "1":
        time.sleep(0.1)
    assert_(t.tmux("display", "-p", "#{pane_dead_status}").strip() == "2", "hellion should exit 2")
    out = t.tmux("capture-pane", "-p", "-J", "-S", "-")
    assert_("no provider has an account 'nope'" in out, "no message: %r" % out)

flow_account_flag_unknown.args = lambda t: ["-a", "nope", "-new", t.work]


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

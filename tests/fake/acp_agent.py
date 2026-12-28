#!/usr/bin/env python3
"""A fake ACP agent for the tests.

Every request Hellion sends is logged, one JSON object a line, to
$HELLION_FAKE/acp.log. Each prompt edits a.txt in the working folder through
an edit tool call (the first also creates new.txt, the second edits c.txt and
d.txt; see edit()), says what it did, and announces a rewind cursor for every
message but the first, as Claude's adapter does. session/load replays one
exchange (An earlier question / An earlier answer.). _session/rewind is accepted;
the Hellion extensions announced are $FAKE_EXT (comma-separated, default:
background,pastes).

FAKE_PROFILE=agy answers initialize as agy does (Antigravity's agentInfo, no
quota/status, no extensions, no steering, no JetBrains Air capabilities); a
prompt with "slow" in it takes a second, one with "markdown" streams markdown
in small pieces, says its exact output tokens (321) and pauses before ending, one with "stream" streams text for
a second; one with "ask" asks a question as
agy's ask_question does (q1 + q1_other) and says the answer.

FAKE_STEER=1 adds steering as Claude's adapter with Hellion's "steered"
extension has it: a prompt with "steer test" in it runs a tool, takes the
_session/steering request sent meanwhile (answered injected, with a steerId),
ends the tool, then says Claude took the message in (_hellion/steer_taken).

The herdr variables it was started with go to $HELLION_FAKE/env.json. A
prompt with "title" in it (agy profile) names the session, as Claude's
adapter does with session_info_update.
"""
import json, os, sys

FAKE_DIR = os.environ.get("HELLION_FAKE") or os.path.join(os.environ.get("XDG_RUNTIME_DIR", "/tmp"), "hellion-fake")
os.makedirs(FAKE_DIR, exist_ok=True)
LOG = open(os.path.join(FAKE_DIR, "acp.log"), "a")
with open(os.path.join(FAKE_DIR, "env.json"), "w") as f:
    json.dump({k: v for k, v in os.environ.items() if k.startswith(("HERDR_", "HELLION_HERDR_")) or k == "PATH"}, f)
EXT = [e for e in os.environ.get("FAKE_EXT", "background,pastes").split(",") if e]
AGY = os.environ.get("FAKE_PROFILE") == "agy"
STEER = os.environ.get("FAKE_STEER") == "1"


def send(o):
    sys.stdout.write(json.dumps(o) + "\n")
    sys.stdout.flush()


def update(sid, u):
    send({"jsonrpc": "2.0", "method": "session/update", "params": {"sessionId": sid, "update": u}})


def edit(sid, tid, name, text, style):
    """Change a file through an edit tool call, reported as the agent named:
    agy (a diff of whole files), claude (a snippet diff, then the old file in
    _meta.hellion.files, as Hellion's Claude extension sends it) or snippet
    (a snippet diff only)."""
    import time
    path = os.path.abspath(name)
    old = open(path).read() if os.path.exists(path) else None
    update(sid, {"sessionUpdate": "tool_call", "toolCallId": tid, "status": "in_progress",
                 "kind": "edit", "title": "Edit " + name, "rawInput": {"Path": path}})
    time.sleep(0.3)  # the agent runs the tool after announcing it
    with open(path, "w") as f:
        f.write(text)
    if style == "agy":
        diff = {"type": "diff", "path": path, "oldText": old, "newText": text}
    else:
        diff = {"type": "diff", "path": path, "oldText": (old or "")[:4], "newText": text[:4]}
    update(sid, {"sessionUpdate": "tool_call_update", "toolCallId": tid, "status": "completed",
                 "content": [diff]})
    if style == "claude":
        update(sid, {"sessionUpdate": "tool_call_update", "toolCallId": tid,
                     "_meta": {"hellion": {"files": [{"path": path, "type": "update", "originalFile": old}]}}})


def shell(sid, tid, command):
    """Run a command as an agent's shell tool would (kind execute), reporting
    only the command and its output: whatever it changes on disk, Hellion has
    to find itself."""
    import subprocess, time
    update(sid, {"sessionUpdate": "tool_call", "toolCallId": tid, "status": "in_progress",
                 "kind": "execute", "title": "Bash", "rawInput": {"command": command}})
    time.sleep(0.2)
    out = subprocess.run(["sh", "-c", command], capture_output=True, text=True).stdout
    update(sid, {"sessionUpdate": "tool_call_update", "toolCallId": tid, "status": "completed",
                 "content": [{"type": "content", "content": {"type": "text", "text": out}}]})


# Shell calls a prompt asks for by a word in it: "shell edit" rewrites b.txt
# with a python heredoc (named in the command), "shell read" only reads it,
# "shell hidden" runs a script that edits tracked.txt (named nowhere: only a
# git working tree gives it away).
SHELL = {
    "shell edit": "python3 - <<'EOF'\np = 'b.txt'\ns = open(p).read()\nopen(p, 'w').write(s.replace('two', 'TWO'))\nEOF",
    "shell read": "cat b.txt",
    "shell hidden": "sh ./change.sh",
    # a file made in a folder outside the work folder, named only relative to
    # the folder the command cd's into; then its odd lines removed
    "shell make": "mkdir -p ../outside && cd ../outside && : > n.txt && for i in 1 2 3 4; do echo $i >> n.txt; done",
    "shell odd": "sleep 0; cd ../outside; sed -i -e '/[13579]$/d' n.txt; cat n.txt",
}

turn, sid, sessions = 0, None, 0
for line in sys.stdin:
    m = json.loads(line)
    method, rid = m.get("method"), m.get("id")
    if method:
        LOG.write(json.dumps({"method": method, "params": m.get("params")}) + "\n")
        LOG.flush()
    if method == "initialize" and AGY:
        send({"jsonrpc": "2.0", "id": rid, "result": {"protocolVersion": 1,
              "agentCapabilities": {"loadSession": True, "sessionCapabilities": {"fork": {}},
                                    "_meta": {"antigravity": {"turnUsage": True}}},
              "agentInfo": {"name": "Antigravity ACP Server", "version": "1.5.30"}}})
    elif method == "initialize":
        send({"jsonrpc": "2.0", "id": rid, "result": {"protocolVersion": 1,
              "agentCapabilities": {"loadSession": True, "quota": {}},
              "_meta": {"hellion": {"extensions": EXT + (["steered"] if STEER else [])},
                        "steering": {"supported": STEER},
                        "jetbrains": {"air": {"version": 1, "capabilities": [
                            "sessionRewind", "asyncTasks", "nativeSubagentSessions"]}}}}})
    elif method == "session/new":
        sessions += 1
        sid = "fake-%d" % sessions
        cfg = [
            {"id": "model", "name": "Model", "type": "select", "currentValue": "gemini-4-neon",
             "options": [{"value": "gemini-4-neon", "name": "Gemini 4 Neon"}, {"value": "gemini-4-carbon", "name": "Gemini 4 Carbon"}]},
            {"id": "thought_level", "name": "Thinking Level", "type": "select", "currentValue": "high",
             "options": [{"value": "low", "name": "Low"}, {"value": "medium", "name": "Medium"}, {"value": "high", "name": "High"}]},
        ] if AGY else [
            {"id": "model", "name": "Model", "type": "select", "currentValue": "opus",
             "options": [{"value": "opus", "name": "Opus"}, {"value": "haiku", "name": "Haiku"}]},
            {"id": "effort", "name": "Effort", "type": "select", "currentValue": "medium",
             "options": [{"value": "low", "name": "Low"}, {"value": "medium", "name": "Medium"}, {"value": "high", "name": "High"}]},
        ]
        send({"jsonrpc": "2.0", "id": rid, "result": {
            "sessionId": sid,
            "configOptions": cfg,
        }})
        update(sid, {"sessionUpdate": "available_commands_update", "availableCommands": [
            {"name": "compact", "description": "Compact the conversation", "input": {"hint": "[what to keep]"}},
            {"name": "model", "description": "Pick the model", "input": {"hint": "[model]"}},
        ]})
    elif method == "session/load":
        sid = m["params"]["sessionId"]
        update(sid, {"sessionUpdate": "user_message_chunk", "content": {"type": "text", "text": "An earlier question"}})
        update(sid, {"sessionUpdate": "agent_message_chunk", "content": {"type": "text", "text": "An earlier answer."}})
        send({"jsonrpc": "2.0", "id": rid, "result": {}})
    elif method == "session/set_config_option":
        send({"jsonrpc": "2.0", "id": rid, "result": {}})
    elif method == "quota/status":
        send({"jsonrpc": "2.0", "id": rid, "result": {
            "pools": [{"poolId": "plan", "label": "Plan usage", "state": "available", "meters": [
                {"meterId": "five_hour", "label": "5-hour limit", "usedPercent": 40.0, "resetsAt": "2026-12-13T15:30:00.000Z"},
                {"meterId": "seven_day", "label": "Weekly limit", "usedPercent": 25.0, "resetsAt": "2026-12-19T00:00:00.000Z"},
            ]}]
        }})
    elif method == "session/prompt" and AGY:
        import time
        text = "".join(b.get("text", "") for b in m["params"]["prompt"] if b.get("type") == "text")
        if "cancel" in text:
            send({"jsonrpc": "2.0", "id": rid, "result": {"stopReason": "cancelled"}})
            continue
        if "slow" in text:
            time.sleep(1)
        if "stream" in text:  # text arriving over about a second
            for i in range(20):
                update(sid, {"sessionUpdate": "agent_message_chunk",
                             "content": {"type": "text", "text": "chunk %d\n\n" % i}})
                time.sleep(0.05)
        if "markdown" in text:  # markdown in small pieces, then a pause before the end
            md = "# A heading\n\nSome **bold** words and `code` here.\n\n- one\n- two\n\n" + "word " * 120 + "\n\n"
            for i in range(0, len(md), 7):
                update(sid, {"sessionUpdate": "agent_message_chunk",
                             "content": {"type": "text", "text": md[i:i + 7]}})
                time.sleep(0.02)
            send({"jsonrpc": "2.0", "method": "_hellion/output_tokens",
                  "params": {"sessionId": sid, "messageId": "m1", "tokens": 321}})
            time.sleep(1.5)
        said = "Got: " + text
        if "title" in text:
            update(sid, {"sessionUpdate": "session_info_update", "title": "The agent's title"})
        if "ask" in text:
            update(sid, {"sessionUpdate": "tool_call", "toolCallId": "q", "name": "ask_question",
                         "status": "in_progress", "kind": "other", "title": "Run ask_question"})
            send({"jsonrpc": "2.0", "id": "e1", "method": "elicitation/create", "params": {
                "sessionId": sid, "toolCallId": "q", "mode": "form", "message": "The agent has a question.",
                "requestedSchema": {"type": "object", "properties": {
                    "q1": {"type": "string", "title": "Which color?",
                           "oneOf": [{"const": "1", "title": "Red"}, {"const": "2", "title": "Blue"}]},
                    "q1_other": {"type": "string", "title": "Other",
                                 "description": "Optional free-form answer to: Which color?"}}}}})
            reply = json.loads(sys.stdin.readline())
            LOG.write(json.dumps({"reply": reply}) + "\n")
            LOG.flush()
            said = "Answer: " + json.dumps((reply.get("result") or {}).get("content"))
        update(sid, {"sessionUpdate": "agent_message_chunk", "content": {"type": "text", "text": said}})
        send({"jsonrpc": "2.0", "id": rid, "result": {"stopReason": "end_turn"}})
    elif method == "session/prompt" and STEER and "steer test" in json.dumps(m["params"]["prompt"]):
        import time
        update(sid, {"sessionUpdate": "tool_call", "toolCallId": "long", "status": "in_progress",
                     "kind": "execute", "title": "Bash", "rawInput": {"command": "sleep 5"}})
        req = json.loads(sys.stdin.readline())  # the message sent while it works
        LOG.write(json.dumps({"method": req.get("method"), "params": req.get("params")}) + "\n")
        LOG.flush()
        send({"jsonrpc": "2.0", "id": req["id"], "result": {"outcome": "injected",
              "_meta": {"hellion": {"steerId": "steer-1"}}}})
        time.sleep(0.8)
        update(sid, {"sessionUpdate": "tool_call_update", "toolCallId": "long", "status": "completed",
                     "content": [{"type": "content", "content": {"type": "text", "text": "slept"}}]})
        send({"jsonrpc": "2.0", "method": "_hellion/steer_taken", "params": {"sessionId": sid, "steerId": "steer-1"}})
        update(sid, {"sessionUpdate": "agent_message_chunk", "content": {"type": "text", "text": "Took your message in."}})
        send({"jsonrpc": "2.0", "id": rid, "result": {"stopReason": "end_turn"}})
    elif method == "session/prompt":
        turn += 1
        said = "".join(b.get("text", "") for b in m["params"]["prompt"] if b.get("type") == "text")
        if "hitlimit" in said:
            import time
            if "slowlimit" in said:
                time.sleep(0.6)
            msg = "You've hit your 5-hour limit · resets 4pm (America/Sao_Paulo) · out of usage credits"
            update(sid, {"sessionUpdate": "agent_message_chunk", "content": {"type": "text", "text": msg}})
            send({"jsonrpc": "2.0", "id": rid, "error": {
                "code": -32003, "message": msg,
                "data": {"poolId": "plan", "meterId": "five_hour", "errorKind": "rate_limit"}}})
            continue
        if "stoprefuse" in said:
            send({"jsonrpc": "2.0", "id": rid, "result": {"stopReason": "refusal"}})
            continue
        if "stopmaxtok" in said:
            send({"jsonrpc": "2.0", "id": rid, "result": {"stopReason": "max_tokens"}})
            continue
        if said.strip().lower().startswith("anim"):
            import time
            sub = said.strip().lower().split()[1] if len(said.strip().split()) > 1 else "help"

            def stream_chunks(kind, text, delay=0.055, chunk_words=2):
                words = text.split(" ")
                for i in range(0, len(words), chunk_words):
                    piece = " ".join(words[i:i + chunk_words])
                    if i + chunk_words < len(words):
                        piece += " "
                    update(sid, {"sessionUpdate": kind, "content": {"type": "text", "text": piece}})
                    time.sleep(delay)

            if sub == "help":
                msg = (
                    "### Animation Playground (`hellion -new fake`)\n\n"
                    "Type any of these prompts to trigger live animations with zero inference cost:\n\n"
                    "- `anim think` - realistic 8-line streamed thought -> spine climb -> roll-up -> answer\n"
                    "- `anim tall` - 18-line tall thought (tests viewport clamping and roll-up pacing)\n"
                    "- `anim stream` - bursty multi-paragraph markdown with code (tests word buffer & chaining)\n"
                    "- `anim tools` - running tools with 30 FPS pulse and green/red completion flashes\n"
                    "- `anim burst` - 5 parallel tool calls landing at once (tests staggered entrance & chaining)\n"
                    "- `anim full` - full turn: thought -> tools -> answer\n"
                    "- `anim work` - a work turn: narrations between runs of tools, a failure, an answer\n\n"
                    "Use `<leader>ad` -> `Animations` / `Stream reveal` to switch presets and modes live."
                )
                stream_chunks("agent_message_chunk", msg, delay=0.03, chunk_words=3)
                send({"jsonrpc": "2.0", "id": rid, "result": {"stopReason": "end_turn"}})
                continue

            if sub in ("think", "full"):
                thought_text = (
                    "Let's trace how the animation timeline coordinates across frames.\n\n"
                    "First, incoming chunks land in the adaptive word buffer so bursts drain at a steady, calm cadence.\n\n"
                    "Second, when thinking finishes, the bottom indicator hands off to the upward climb along the spine.\n\n"
                    "Third, each passed line settles to a quiet dim shade before the top header blooms and the block rolls up."
                )
                stream_chunks("agent_thought_chunk", thought_text, delay=0.06, chunk_words=2)
                time.sleep(0.15)
                if sub == "full":
                    update(sid, {"sessionUpdate": "tool_call", "toolCallId": "anim-t1",
                                 "status": "in_progress", "kind": "execute", "title": "Bash",
                                 "rawInput": {"command": "echo 'checking animations'"}})
                    time.sleep(0.9)
                    update(sid, {"sessionUpdate": "tool_call_update", "toolCallId": "anim-t1",
                                 "status": "completed", "rawOutput": "checking animations\n"})
                    update(sid, {"sessionUpdate": "tool_call", "toolCallId": "anim-t2",
                                 "status": "in_progress", "kind": "execute", "title": "Bash",
                                 "rawInput": {"command": "false"}})
                    time.sleep(0.7)
                    update(sid, {"sessionUpdate": "tool_call_update", "toolCallId": "anim-t2",
                                 "status": "failed", "rawOutput": "exit code 1"})
                    time.sleep(0.2)
                ans = (
                    "Here is the streamed reply right after the thought consolidation. "
                    "Notice how each new word immediately turns the previous word solid, "
                    "keeping the leading edge crisp without leaving dim words mid-phrase."
                )
                stream_chunks("agent_message_chunk", ans, delay=0.06, chunk_words=2)
                send({"jsonrpc": "2.0", "id": rid, "result": {"stopReason": "end_turn"}})
                continue

            if sub == "work":
                # one realistic turn for the work block: narrations between runs
                # of tools, one run past the peek cap, a failure, a thought
                run = str(int(time.time() * 1000))
                n = [0]

                def tool(title, kind, raw, out, secs=0.6, status="completed"):
                    n[0] += 1
                    tid = "w%s-%d" % (run, n[0])
                    update(sid, {"sessionUpdate": "tool_call", "toolCallId": tid, "status": "in_progress",
                                 "kind": kind, "title": title, "rawInput": raw})
                    time.sleep(secs)
                    update(sid, {"sessionUpdate": "tool_call_update", "toolCallId": tid,
                                 "status": status, "rawOutput": out})
                    time.sleep(0.15)

                def bash(cmd, desc, out="ok\n", secs=0.6, status="completed"):
                    tool("Bash", "execute", {"command": cmd, "description": desc}, out, secs, status)

                def read(path):
                    tool("Read", "read", {"file_path": path}, "(file contents)\n", 0.35)

                stream_chunks("agent_message_chunk",
                              "Checking what is installed first, and which SDK the adapter bundles, "
                              "before changing anything.", delay=0.04, chunk_words=3)
                time.sleep(0.2)
                bash("npm ls -g --depth=0", "List global packages", "claude-agent-acp@0.117.1\n", 0.8)
                bash("npm view @agentclientprotocol/claude-agent-acp version", "Check the latest version", "0.120.1\n", 0.9)
                read("package.json")
                stream_chunks("agent_message_chunk",
                              "The installed adapter is three versions behind, and its bundled SDK only knows "
                              "the older model. The install has to go to the user prefix, not /usr, so I will "
                              "pass the prefix explicitly and then check the bundled SDK again.",
                              delay=0.04, chunk_words=3)
                time.sleep(0.2)
                bash("npm install -g @agentclientprotocol/claude-agent-acp@0.120.1", "Install the new adapter",
                     "EACCES: permission denied, mkdir '/usr/lib/node_modules'\n", 1.0, "failed")
                bash("npm install -g --prefix ~/.npm-global @agentclientprotocol/claude-agent-acp@0.120.1",
                     "Install into the user prefix", "changed 108 packages in 4s\n", 1.4)
                bash("node -p \"require('./package.json').version\"", "Confirm the adapter version", "0.120.1\n")
                bash("grep -c claude-opus sdk.mjs", "Search the SDK for model ids", "4\n")
                read("node_modules/@anthropic-ai/claude-agent-sdk/package.json")
                n[0] += 1
                tid = "w%s-%d" % (run, n[0])
                diff = [{"type": "diff", "path": "package.json", "oldText": "a\nb\n", "newText": "a\nc\nd\n"}]
                update(sid, {"sessionUpdate": "tool_call", "toolCallId": tid, "status": "in_progress", "kind": "edit",
                             "title": "Edit", "rawInput": {"file_path": "package.json", "old_string": "a\nb\n",
                                                          "new_string": "a\nc\nd\n"}, "content": diff})
                time.sleep(0.5)
                update(sid, {"sessionUpdate": "tool_call_update", "toolCallId": tid, "status": "completed", "content": diff})
                time.sleep(0.6)
                stream_chunks("agent_thought_chunk",
                              "The wrapper reaches into dist internals, so the imports are what could break.",
                              delay=0.05, chunk_words=3)
                time.sleep(0.2)
                stream_chunks("agent_message_chunk",
                              "Installed and the SDK knows the new model. The wrapper imports internals from the "
                              "adapter, so last I check those still exist and run the tests against it.",
                              delay=0.04, chunk_words=3)
                time.sleep(0.2)
                read("adapters/claude/hellion-claude-acp.mjs")
                bash("ls dist/v1/acp-agent.js dist/utils.js", "Check the wrapper's imports", "dist/v1/acp-agent.js\ndist/utils.js\n")
                bash("./tests/run.sh", "Run the test suite", "Summary: 24 passed, 0 failed\n", 2.2)
                time.sleep(0.3)
                stream_chunks("agent_message_chunk",
                              "Done: the adapter is on 0.120.1, the wrapper loads fine, and all 24 tests pass. "
                              "New sessions pick the new model; the one already open keeps the old adapter "
                              "until it restarts.", delay=0.05, chunk_words=2)
                send({"jsonrpc": "2.0", "id": rid, "result": {"stopReason": "end_turn"}})
                continue

            if sub == "tall":
                lines = [f"Step {i}: Checking layout alignment, spine continuity, and roll-up pacing across row {i}." for i in range(1, 17)]
                stream_chunks("agent_thought_chunk", "\n".join(lines), delay=0.04, chunk_words=4)
                time.sleep(0.15)
                stream_chunks("agent_message_chunk", "Tall thought finished climbing and rolling up cleanly.", delay=0.05, chunk_words=2)
                send({"jsonrpc": "2.0", "id": rid, "result": {"stopReason": "end_turn"}})
                continue

            if sub == "stream":
                # Simulate realistic bursty chunks (alternating small and big bursts)
                bursts = [
                    "### Streaming Buffer Test\n\n",
                    "Real agents rarely emit text at a uniform cadence. ",
                    "Sometimes they trickle ", "one ", "word ", "at ", "a ", "time, ",
                    "and then suddenly dump an entire sentence or paragraph in a single JSON-RPC notification.\n\n",
                    "With whole-word buffering and strict chaining, ",
                    "bursts smooth out into a calm flow while ",
                    "**bold text**, `inline code`, and ",
                    "code blocks render without reflowing:\n\n",
                    "```lua\nlocal anim = require('hellion.anim')\nanim.setup_highlights()\n```\n\n",
                    "And when the turn ends, the final word finishes fading cleanly to solid."
                ]
                for i, b in enumerate(bursts):
                    update(sid, {"sessionUpdate": "agent_message_chunk", "content": {"type": "text", "text": b}})
                    time.sleep(0.16 if i % 3 == 0 else 0.05)
                send({"jsonrpc": "2.0", "id": rid, "result": {"stopReason": "end_turn"}})
                continue

            if sub == "burst":
                # Emit 5 parallel tool calls in a single burst to show staggered entrance + chaining
                calls = [
                    ("burst-1", "Read", "lua/hellion/anim/init.lua"),
                    ("burst-2", "Read", "lua/hellion/anim/enter.lua"),
                    ("burst-3", "Grep", "HellionEnterFade"),
                    ("burst-4", "Read", "lua/hellion/render.lua"),
                    ("burst-5", "Bash", "git status -s"),
                ]
                for tid_c, title, arg in calls:
                    update(sid, {"sessionUpdate": "tool_call", "toolCallId": tid_c,
                                 "status": "in_progress", "kind": "other", "title": title,
                                 "rawInput": {"path": arg}})
                time.sleep(0.9)
                for tid_c, _, _ in calls:
                    update(sid, {"sessionUpdate": "tool_call_update", "toolCallId": tid_c,
                                 "status": "completed", "rawOutput": "ok"})
                    time.sleep(0.12)
                stream_chunks("agent_message_chunk", "All 5 tools landed in a chained cascade and completed.", delay=0.05, chunk_words=2)
                send({"jsonrpc": "2.0", "id": rid, "result": {"stopReason": "end_turn"}})
                continue

            if sub == "tools":
                update(sid, {"sessionUpdate": "tool_call", "toolCallId": "anim-ok",
                             "status": "in_progress", "kind": "execute", "title": "Bash",
                             "rawInput": {"command": "pytest -q"}})
                time.sleep(1.1)
                update(sid, {"sessionUpdate": "tool_call_update", "toolCallId": "anim-ok",
                             "status": "completed", "rawOutput": "12 passed in 0.4s\n"})
                time.sleep(0.25)
                update(sid, {"sessionUpdate": "tool_call", "toolCallId": "anim-err",
                             "status": "in_progress", "kind": "execute", "title": "Bash",
                             "rawInput": {"command": "lint --strict"}})
                time.sleep(0.9)
                update(sid, {"sessionUpdate": "tool_call_update", "toolCallId": "anim-err",
                             "status": "failed", "rawOutput": "1 warning treated as error\n"})
                stream_chunks("agent_message_chunk", "Both tools finished (green bloom on pass, red bloom on error).", delay=0.05, chunk_words=2)
                send({"jsonrpc": "2.0", "id": rid, "result": {"stopReason": "end_turn"}})
                continue

        # In interactive playground mode (no HELLION_FAKE set by tests/run.sh),
        # avoid creating test files like a.txt in the user's real workspace.
        if not os.environ.get("HELLION_FAKE") and "thinkonly" not in said and "thinktools" not in said:
            update(sid, {"sessionUpdate": "agent_message_chunk", "content": {
                "type": "text",
                "text": "Playground mode: try `anim think`, `anim tall`, `anim stream`, `anim tools`, `anim full`, or `anim help`.",
            }})
            send({"jsonrpc": "2.0", "id": rid, "result": {"stopReason": "end_turn"}})
            continue

        if "thinkonly" in said:
            import time
            update(sid, {"sessionUpdate": "agent_thought_chunk",
                         "content": {"type": "text", "text": "**Planning** the reply.\n\nSecond line of thought."}})
            time.sleep(0.5)
            update(sid, {"sessionUpdate": "agent_message_chunk",
                         "content": {"type": "text", "text": "Here is the clean answer."}})
            send({"jsonrpc": "2.0", "id": rid, "result": {"stopReason": "end_turn"}})
            continue
        if "thinktools" in said:
            update(sid, {"sessionUpdate": "agent_thought_chunk",
                         "content": {"type": "text", "text": "First thought before tools."}})
            # One tool arriving already completed in tool_call (no tool_call_update)
            update(sid, {"sessionUpdate": "tool_call", "toolCallId": "done-at-start", "status": "completed",
                         "kind": "other", "title": "update_steps", "rawOutput": "OK"})
            update(sid, {"sessionUpdate": "agent_thought_chunk",
                         "content": {"type": "text", "text": "Second thought between tools."}})
            # One tool that never receives a tool_call_update before the turn ends
            update(sid, {"sessionUpdate": "tool_call", "toolCallId": "no-finish", "status": "in_progress",
                         "kind": "other", "title": "update_steps"})
            update(sid, {"sessionUpdate": "agent_thought_chunk",
                         "content": {"type": "text", "text": "Final thought after tools."}})
            update(sid, {"sessionUpdate": "agent_message_chunk",
                         "content": {"type": "text", "text": "All done with tools."}})
            send({"jsonrpc": "2.0", "id": rid, "result": {"stopReason": "end_turn"}})
            continue
        if "splitwork" in said:
            edit(sid, "sp-1", "a.txt", "before 1\n", "agy")
            edit(sid, "sp-2", "b.txt", "before 2\n", "agy")
            update(sid, {"sessionUpdate": "agent_message_chunk",
                         "content": {"type": "text", "text": "Proposal before approval."}})
            send({"jsonrpc": "2.0", "id": "p1", "method": "session/request_permission", "params": {
                "sessionId": sid, "toolCall": {"title": "Run deploy"},
                "options": [{"optionId": "allow", "name": "Allow"}, {"optionId": "deny", "name": "Deny"}]}})
            reply = json.loads(sys.stdin.readline())
            LOG.write(json.dumps({"perm_reply": reply}) + "\n")
            LOG.flush()
            edit(sid, "sp-3", "c.txt", "after 1\n", "agy")
            edit(sid, "sp-4", "d.txt", "after 2\n", "agy")
            update(sid, {"sessionUpdate": "agent_message_chunk",
                         "content": {"type": "text", "text": "Done after approval."}})
            send({"jsonrpc": "2.0", "id": rid, "result": {"stopReason": "end_turn"}})
            continue
        edit(sid, "t%d-a" % turn, "a.txt", "agent turn %d\n" % turn, "agy")
        if "compactme" in said:  # a compaction that takes a second, then reports its sizes
            import time
            update(sid, {"sessionUpdate": "compaction_update", "compactionId": "c1", "status": "in_progress",
                         "_meta": {"jetbrains": {"air": {"contextCompaction": {"trigger": "manual"}}}}})
            time.sleep(1)
            update(sid, {"sessionUpdate": "compaction_update", "compactionId": "c1", "status": "completed",
                         "_meta": {"jetbrains": {"air": {"contextCompaction": {
                             "trigger": "manual", "preTokens": 120000, "postTokens": 30000, "durationMs": 1000}}}}})
        for word, command in SHELL.items():
            if word in said:
                shell(sid, "t%d-%s" % (turn, word.split()[1]), command)
        if "notes" in said:  # an inline task between two calls: a group with gap rows in it
            update(sid, {"sessionUpdate": "async_task_spawned", "asyncTaskId": "bg-%d" % turn,
                         "description": "background check"})
            update(sid, {"sessionUpdate": "async_task_state_update", "asyncTaskId": "bg-%d" % turn,
                         "state": "completed", "summary": "Background task finished."})
            edit(sid, "t%d-n" % turn, "n.txt", "noted\n", "agy")
        if turn == 1:
            edit(sid, "t1-new", "new.txt", "made by agent\n", "agy")
            for name in ("c.txt", "d.txt"):  # as a shell command would: not tracked
                with open(name, "w") as f:
                    f.write("%s before turn 2\n" % name)
        if turn == 2:
            edit(sid, "t2-c", "c.txt", "c.txt after turn 2\n", "claude")
            edit(sid, "t2-d", "d.txt", "d.txt after turn 2\n", "snippet")
        if turn > 1:
            update(sid, {"sessionUpdate": "cursor_update", "cursorId": "before:uuid-%d" % turn,
                         "capabilities": {"fork": {}, "rewind": {}}})
        update(sid, {"sessionUpdate": "agent_message_chunk",
                     "content": {"type": "text", "text": "Edited a.txt (turn %d)." % turn}})
        send({"jsonrpc": "2.0", "id": rid, "result": {"stopReason": "end_turn"}})
    elif method == "_session/rewind":
        send({"jsonrpc": "2.0", "id": rid, "result": {"rewound": True}})
    elif method == "_session/async_task/stop":
        send({"jsonrpc": "2.0", "id": rid, "result": {"stopped": False, "backgrounded": True}})
    elif rid is not None:
        send({"jsonrpc": "2.0", "id": rid, "error": {"code": -32601, "message": "not in the fake"}})

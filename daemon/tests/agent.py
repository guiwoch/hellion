#!/usr/bin/env python3
"""A small agent for the tests. What a prompt says is what it does, word by word:
say X | think X | call NAME | write FILE X | sh COMMAND | ask | env NAME | allow | wait | die | fail | shell FILE | agent X. It remembers what was said, for session/load."""
import json, os, subprocess, sys
store = os.environ["AGENT_STORE"]
lines = iter(sys.stdin.readline, "")
n = 0
def out(o): print(json.dumps({"jsonrpc": "2.0", **o}), flush=True)
def up(what, **u): out({"method": "session/update", "params": {"sessionId": sid, "update": {"sessionUpdate": what, **u}}})
def text(kind, t): up(kind, content={"type": "text", "text": t})
def request(method, params):
    global n
    n += 1
    out({"id": f"a{n}", "method": method, "params": params})
    while True:
        m = json.loads(next(lines))
        if m.get("id") == f"a{n}": return m["result"]
        later.append(m)
later, sid, cancelled, begun = [], "", False, 0
def cursor(n): up("cursor_update", cursorId=f"before:{n}", capabilities={"rewind": {}})
def keep(who, t): open(os.path.join(store, sid), "a").write(json.dumps([who, t]) + "\n")
def turn(m):
    global begun
    prompt = "".join(p.get("text", f"<{p['type']}>") for p in m["params"]["prompt"])
    keep("user", prompt)
    if "back" in sys.argv: cursor(sum(1 for l in open(os.path.join(store, sid)) if json.loads(l)[0] == "user"))
    for w in prompt.split(" ; "):
        do, _, x = w.partition(" ")
        if do == "say":
            for piece in x.split(" "): text("agent_message_chunk", piece + " ")
            keep("agent", x + " ")
        elif do == "env": text("agent_message_chunk", str(os.environ.get(x)))
        elif do == "think": text("agent_thought_chunk", x)
        elif do == "call":
            up("tool_call", toolCallId="c1", title=x, kind="read", rawInput={"path": "/x"}, _meta={"claudeCode": {"toolName": x}})
            up("tool_call_update", toolCallId="c1", status="completed", content=[{"type": "content", "content": {"type": "text", "text": "done it"}}])
        elif do == "write":
            name, _, t = x.partition(" ")
            old = open(name).read() if os.path.exists(name) else None
            up("tool_call", toolCallId="w" + name, title="Write", kind="edit", rawInput={"file_path": name, "content": t}, _meta={"claudeCode": {"toolName": "Write"}})
            open(name, "w").write(t)
            up("tool_call_update", toolCallId="w" + name, status="completed", _meta={"hellion": {"files": [{"path": os.path.abspath(name), "type": "create" if old is None else "update", "originalFile": old}]}})
        elif do == "sh":
            begun += 1
            up("tool_call", toolCallId=f"sh{begun}", title=x, kind="execute", rawInput={"command": x}, _meta={"claudeCode": {"toolName": "Bash"}})
            import time; time.sleep(0.15) # (as an agent takes its time)
            r = subprocess.run(x, shell=True, capture_output=True, text=True)
            up("tool_call_update", toolCallId=f"sh{begun}", status="completed", content=[{"type": "content", "content": {"type": "text", "text": r.stdout}}])
            time.sleep(0.15)
        elif do == "allow":
            r = request("session/request_permission", {"sessionId": sid, "toolCall": {"toolCallId": "c9", "title": "rm"}, "options": [{"optionId": "y", "name": "Yes"}, {"optionId": "n", "name": "No"}]})
            text("agent_message_chunk", json.dumps(r["outcome"]))
        elif do == "ask":
            r = request("elicitation/create", {"message": "Tell me", "requestedSchema": {"properties": {
                "question_0": {"title": "Colour", "description": "Which?", "oneOf": [{"const": "r", "title": "Red"}, {"const": "b", "title": "Blue"}]}, "question_0_custom": {"type": "string"},
                "question_1": {"title": "Where", "description": "And where?", "type": "array", "items": {"enum": ["here", "there"]}}}}})
            text("agent_message_chunk", json.dumps(r, sort_keys=True))
        elif do == "wait":
            while True:
                m2 = json.loads(next(lines))
                if m2.get("method") == "session/cancel": return {"stopReason": "cancelled"}
                later.append(m2)
        elif do == "shell":
            up("async_task_spawned", asyncTaskId="s1", taskType="shell", description="build", canStop=True, **({"outputFilePath": os.path.abspath(x)} if x else {}))
        elif do == "agent":
            up("tool_call", toolCallId="g1", title="Agent", kind="think", rawInput={"description": x, "prompt": "find " + x, "subagent_type": "Explore"}, _meta={"claudeCode": {"toolName": "Agent"}})
            up("subagent_spawned", subagentSessionId="sub1", toolCallId="g1", description=x)
            for t in ["looked ", "for " + x]: out({"method": "session/update", "params": {"sessionId": "sub1", "update": {"sessionUpdate": "agent_message_chunk", "content": {"type": "text", "text": t}}}})
        elif do == "die": print("out of memory", file=sys.stderr, flush=True); os._exit(3)
        elif do == "fail": return None
    return {"stopReason": "end_turn"}
# (with "options": a model that sets the effort back when it is changed, and that has none when small)
chosen = {"model": "big", "effort": "high", "fast": False}
def options():
    def o(id, name, what, *values): return {"id": id, "name": name, "category": what, "currentValue": chosen[id], "options": [{"value": v, "name": str(v).capitalize()} for v in values]}
    return [o("model", "Model", "model", "big", "huge", "small")] + ([o("effort", "Effort", "thought_level", "default", "low", "high")] if chosen["model"] != "small" else []) + [o("fast", "Fast mode", None, True, False)]
while True:
    try: m = later.pop(0) if later else json.loads(next(lines))
    except StopIteration: break
    method, rid = m.get("method"), m.get("id")
    if method == "initialize":
        out({"id": rid, "result": {"agentCapabilities": {"loadSession": True}, "_meta": {"jetbrains": {"air": {"capabilities": ["asyncTasks"] + (["sessionRewind"] if "back" in sys.argv else [])}}}}})
    elif method == "session/new":
        begun += 1
        sid = f"s{os.getpid()}-{begun}"
        if "options" in sys.argv: out({"id": rid, "result": {"sessionId": sid, "configOptions": options()}})
        else: out({"id": rid, "result": {"sessionId": sid, "models": {"currentModelId": "small", "availableModels": [{"modelId": "small", "name": "Small"}, {"modelId": "big", "name": "Big"}]}}})
    elif method == "session/load":
        sid = m["params"]["sessionId"]
        said = 0
        for l in open(os.path.join(store, sid)):
            who, t = json.loads(l)
            text("user_message_chunk" if who == "user" else "agent_message_chunk", t)
            if who == "user" and "back" in sys.argv:
                said += 1
                cursor(said)
        out({"id": rid, "result": {}})
    elif method == "session/prompt":
        r = turn(m)
        out({"id": rid, "result": r} if r else {"id": rid, "error": {"code": 1, "message": "Internal error", "data": {"details": "no credit"}}})
    elif method == "_session/rewind":
        n, kept = int(m["params"]["cursorId"][7:]), []
        for l in open(os.path.join(store, sid)):
            n -= json.loads(l)[0] == "user"
            if n <= 0: break
            kept.append(l)
        open(os.path.join(store, sid), "w").writelines(kept)
        out({"id": rid, "result": {"rewound": True}})
    elif method == "session/set_model": out({"id": rid, "result": {}})
    elif method == "session/set_config_option":
        chosen[m["params"]["configId"]] = m["params"]["value"]
        if m["params"]["configId"] == "model": chosen["effort"] = "default"
        out({"id": rid, "result": {"configOptions": options()}})
    elif method == "_session/async_task/stop":
        up("async_task_state_update", asyncTaskId=m["params"]["asyncTaskId"], state="cancelled", summary="stopped")
        out({"id": rid, "result": {}})
    elif rid is not None: out({"id": rid, "error": {"code": -1, "message": "what?"}})

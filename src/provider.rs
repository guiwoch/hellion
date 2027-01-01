//! Provider and adapter-specific protocol extensions and workarounds.
//! Kept in one place so `acp.rs` and `session.rs` stay provider-agnostic.
use crate::disk::Was;
use serde_json::{Map, Value, json};

pub const BACKGROUND_TASK_ID: &str = "hellion:background";

/// Client capabilities advertised during ACP `initialize`.
pub fn init_capabilities() -> Value {
    json!({
        "fs": { "readTextFile": false, "writeTextFile": false },
        "terminal": false,
        "session": { "cursors": {}, "compaction": {} },
        "elicitation": { "form": {} },
        "subagents": {},
        "_meta": {
            "jetbrains": {
                "air": {
                    "version": 1,
                    "capabilities": [
                        "sessionRewind",
                        "asyncTasks",
                        "nativeSubagentSessions",
                        "backgroundSubagents",
                        "loadReplayEnd"
                    ]
                }
            }
        }
    })
}

/// Capabilities extracted from an agent's `initialize` response: `(can_map, tells_taken, load_session)`.
pub fn capabilities_from_init(res: &Value) -> (Value, bool, bool) {
    let has = |list: &Value, x: &str| list.as_array().is_some_and(|l| l.iter().any(|v| v == x));
    let ext = &res["_meta"]["hellion"]["extensions"];
    let air = &res["_meta"]["jetbrains"]["air"]["capabilities"];
    let caps = if res["agentCapabilities"].is_null() { &res["capabilities"] } else { &res["agentCapabilities"] };
    let can = |yes: bool, what: &str| if yes { json!(true) } else { json!(format!("this agent can't {what}")) };
    let tells_taken = has(ext, "steered");
    let load_session = caps["loadSession"] == true;
    let map = json!({
        "steer": can(res["_meta"]["steering"]["supported"] == true, "take a message while it works: it waits"),
        "background": can(has(ext, "background"), "let running calls go on by themselves"),
        "pastes": can(has(ext, "pastes"), "tell pasted text from typed"),
        "tasks": can(has(air, "asyncTasks"), "tell about or end what runs beside it"),
        "rewind": can(has(air, "sessionRewind"), "go back to an earlier message"),
        "limits": can(!caps["quota"].is_null() && caps["quota"] != false, "tell the plan's limits"),
        "resume": can(load_session, "continue an old session"),
        "images": can(caps["promptCapabilities"]["image"] == true, "look at images"),
    });
    (map, tells_taken, load_session)
}

pub fn steer_id(res: &Value) -> &Value {
    &res["_meta"]["hellion"]["steerId"]
}

pub fn pastes_meta(pastes: &[&str]) -> Value {
    if pastes.is_empty() { Value::Null } else { json!({ "hellion": { "pastes": pastes } }) }
}

/// Parent task id from provider metadata (Claude's `parentToolUseId`).
pub fn parent_tool_use_id(update: &Value) -> Option<&str> {
    update["_meta"]["claudeCode"]["parentToolUseId"].as_str()
}

/// Explicit tool name override from provider metadata (Claude's `toolName`).
pub fn tool_name_override(update: &Value) -> Option<&str> {
    update["_meta"]["claudeCode"]["toolName"].as_str()
}

/// Pre-edit file snapshots reported via Hellion adapter metadata.
pub fn pre_edit_files(update: &Value) -> Option<Vec<(String, Was)>> {
    let files = update["_meta"]["hellion"]["files"].as_array()?;
    Some(files.iter().filter_map(|f| {
        let path = f["path"].as_str()?.to_string();
        let was = if f["type"] == "create" {
            Was::Absent
        } else {
            f["originalFile"].as_str().map_or(Was::Unknown("its old contents were not reported"), |t| Was::Text(t.into()))
        };
        Some((path, was))
    }).collect())
}

/// Compaction metadata (JetBrains Air `contextCompaction`).
pub fn compaction_meta(update: &Value) -> &Value {
    &update["_meta"]["jetbrains"]["air"]["contextCompaction"]
}

/// Synthetic call id embedded in replayed subagent session ids.
pub fn replay_subagent_call(theirs: &str) -> Option<&str> {
    theirs.split_once(":replay-subagent:").map(|x| x.1)
}

/// Heuristic for providers whose ask-user tool doesn't pass `toolCallId` on elicitation (e.g. agy).
pub fn is_ask_tool_entry(entry: &Map<String, Value>) -> bool {
    let asks = |f: &str| entry.get(f).and_then(Value::as_str).is_some_and(|s| s.contains("ask_question"));
    entry["kind"] == "tool" && entry["state"] == "running" && (asks("name") || asks("title"))
}

/// Free-text companion field for an elicitation choice field (Claude `_custom`, agy `_other`).
pub fn custom_answer_field(props: &Map<String, Value>, key: &str) -> Option<String> {
    ["_custom", "_other"].iter().map(|s| format!("{key}{s}")).find(|k| props.contains_key(k))
}

/// Whether a schema property is only a companion custom-answer field rather than its own question.
pub fn is_companion_field(props: &Map<String, Value>, key: &str) -> bool {
    let base = key.strip_suffix("_custom").or_else(|| key.strip_suffix("_other"));
    base.is_some_and(|o| props.contains_key(o)) || !props[key]["_meta"]["_askUserQuestionCustomAnswer"].is_null()
}

/// Convert `agy usage --json` output into our normalized `limits` pools array.
pub fn agy_pools(raw: &Value, model_name: Option<&str>) -> Option<Value> {
    let groups = raw["command"]["data"]["groups"].as_array()?;
    let mut pools: Vec<Value> = Vec::new();
    let mut plan_idx: Option<usize> = None;
    for g in groups {
        let mut meters = Vec::new();
        for b in g["buckets"].as_array().into_iter().flatten() {
            let win = b["window"].as_str().unwrap_or("");
            let (mid, label) = match win {
                "5h" => ("five_hour", "5-hour limit"),
                "weekly" => ("seven_day", "Weekly limit"),
                _ => (b["id"].as_str().unwrap_or(win), b["name"].as_str().unwrap_or(win)),
            };
            let used = b["remaining_fraction"].as_f64().map(|f| (1.0 - f) * 100.0);
            meters.push(json!({ "meterId": mid, "label": label, "resetsAt": b["reset_time"], "usedPercent": used }));
        }
        let desc = g["description"].as_str().unwrap_or("");
        if plan_idx.is_none() {
            if let (Some(m), Some((_, names))) = (model_name, desc.split_once(':')) {
                if names.split(',').map(str::trim).any(|n| !n.is_empty() && m.starts_with(n)) {
                    plan_idx = Some(pools.len());
                }
            }
        }
        pools.push(json!({ "poolId": g["name"], "label": g["name"], "meters": meters }));
    }
    if let Some(i) = plan_idx.or((!pools.is_empty()).then_some(0)) {
        pools[i]["poolId"] = json!("plan");
    }
    Some(Value::Array(pools))
}

//! What exists and what can be asked: schema.json, checked against.
use serde_json::{Map, Value};
use std::sync::LazyLock;

pub static SCHEMA: LazyLock<Value> = LazyLock::new(|| serde_json::from_str(include_str!("../schema.json")).expect("schema.json"));

fn fits(kind: &str, v: &Value) -> bool {
    match kind {
        "text" => v.is_string(),
        "bool" => v.is_boolean(),
        "number" => v.as_u64().is_some(),
        "list" => v.is_array(),
        "object" => v.is_object(),
        _ => true,
    }
}

/// Is this an action, with all it takes and nothing else?
pub fn check(action: &str, given: &Map<String, Value>) -> Result<&'static Value, String> {
    let a = SCHEMA["actions"].get(action).ok_or_else(|| format!("there is no action {action:?}"))?;
    let takes = a["takes"].as_object().expect("takes");
    for (name, kind) in takes {
        let (name, needed) = name.strip_suffix('?').map_or((name.as_str(), true), |n| (n, false));
        match given.get(name) {
            None if needed => return Err(format!("{action} needs {name:?}")),
            Some(v) if !fits(kind.as_str().unwrap_or("any"), v) => return Err(format!("{action}: {name:?} should be: {}", kind.as_str().unwrap_or("any"))),
            _ => {}
        }
    }
    for name in given.keys() {
        if !takes.contains_key(name) && !takes.contains_key(&format!("{name}?")) {
            return Err(format!("{action} doesn't take {name:?}"));
        }
    }
    Ok(a)
}

/// May it be done in this state? Else why not.
pub fn allowed(action: &str, a: &Value, state: &str, can: &Value) -> Result<(), String> {
    if let Some(when) = a["when"].as_array() {
        if !when.iter().any(|w| w == state) {
            return Err(format!("{action} can't be done while the session is {state}"));
        }
    }
    if let Some(ability) = a["ability"].as_str() {
        if can[ability] != true {
            return Err(can[ability].as_str().unwrap_or("this agent can't do that").to_string());
        }
    }
    Ok(())
}

/// Does the schema know these fields? (What is told to clients is checked in tests and in debug builds.)
pub fn known(thing: &str, fields: &Map<String, Value>) -> Result<(), String> {
    let t = SCHEMA["things"].get(thing).ok_or_else(|| format!("no thing {thing:?}"))?;
    fields.keys().try_for_each(|f| t.get(f).map(|_| ()).ok_or_else(|| format!("{thing} has no field {f:?}")))
}

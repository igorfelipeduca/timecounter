use serde_json::{json, Value};
use std::{
    env, fs,
    path::{Path, PathBuf},
};
use toml_edit::{value, Array, DocumentMut, Item, Table};

pub const AGENTS: [&str; 3] = ["claude", "codex", "opencode"];
const EVENTS: [&str; 4] = ["UserPromptSubmit", "PreToolUse", "PostToolUse", "Stop"];

fn home() -> Result<PathBuf, String> {
    env::var_os("USERPROFILE")
        .map(PathBuf::from)
        .ok_or("Missing USERPROFILE".into())
}
pub fn agent_dir(agent: &str) -> Result<PathBuf, String> {
    let base = home()?;
    Ok(match agent {
        "claude" => env::var_os("CLAUDE_CONFIG_DIR")
            .map(PathBuf::from)
            .unwrap_or_else(|| base.join(".claude")),
        "codex" => env::var_os("CODEX_HOME")
            .map(PathBuf::from)
            .unwrap_or_else(|| base.join(".codex")),
        "opencode" => env::var_os("XDG_CONFIG_HOME")
            .map(PathBuf::from)
            .unwrap_or_else(|| base.join(".config"))
            .join("opencode"),
        _ => return Err("Choose claude, codex or opencode".into()),
    })
}
fn text(path: &Path) -> Result<String, String> {
    match fs::read_to_string(path) {
        Ok(s) => Ok(s),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(String::new()),
        Err(e) => Err(format!("{}: {e}", path.display())),
    }
}
fn read(path: &Path) -> Result<Value, String> {
    let s = text(path)?;
    if s.is_empty() {
        return Ok(json!({}));
    }
    serde_json::from_str(s.trim_start_matches('\u{feff}'))
        .map_err(|e| format!("{}: {e}", path.display()))
}
fn save(path: &Path, s: &str) -> Result<(), String> {
    let original = text(path)?;
    if original == s {
        return Ok(());
    }
    if let Some(parent) = path.parent() {
        fs::create_dir_all(parent).map_err(|e| e.to_string())?
    }
    if path.exists() {
        let backup = path.with_file_name(format!(
            "{}.timecounter-backup",
            path.file_name().unwrap().to_string_lossy()
        ));
        if !backup.exists() {
            fs::copy(path, backup).map_err(|e| e.to_string())?;
        }
    }
    let tmp = path.with_file_name(format!(".timecounter-{}.tmp", std::process::id()));
    use std::io::Write;
    let mut out = fs::OpenOptions::new()
        .write(true)
        .create_new(true)
        .open(&tmp)
        .map_err(|e| e.to_string())?;
    let wrote = out.write_all(s.as_bytes()).and_then(|_| out.sync_all());
    drop(out);
    if let Err(e) = wrote.and_then(|_| fs::rename(&tmp, path)) {
        let _ = fs::remove_file(tmp);
        return Err(format!("{}: {e}", path.display()));
    }
    Ok(())
}
fn child<'a>(v: &'a mut Value, k: &str) -> Result<&'a mut Value, String> {
    let x = v
        .as_object_mut()
        .ok_or("Expected a JSON object")?
        .entry(k)
        .or_insert_with(|| json!({}));
    if !x.is_object() {
        return Err(format!(
            "Unexpected format for {k}. Existing settings kept."
        ));
    }
    Ok(x)
}
fn hooks(v: &mut Value, exe: &str, agent: &str) -> Result<(), String> {
    let command = format!("\"{}\" hook {agent}", exe.replace('\\', "/"));
    let events = child(v, "hooks")?;
    for event in EVENTS {
        let groups = events
            .as_object_mut()
            .unwrap()
            .entry(event)
            .or_insert_with(|| json!([]))
            .as_array_mut()
            .ok_or_else(|| format!("Unexpected format for {event}"))?;
        let mut installed = false;
        for group in groups.iter_mut() {
            if let Some(list) = group["hooks"].as_array_mut() {
                list.retain_mut(|h| {
                    let old = h["command"].as_str().unwrap_or("").to_ascii_lowercase();
                    if !(old.ends_with("timecountercli.exe\" hook")
                        || old.ends_with(&format!("timecountercli.exe\" hook {agent}")))
                    {
                        return true;
                    }
                    if installed {
                        return false;
                    }
                    h["command"] = json!(command);
                    installed = true;
                    true
                });
            }
        }
        groups.retain(|g| !g["hooks"].as_array().is_some_and(Vec::is_empty));
        if !installed {
            groups.push(json!({"hooks":[{"type":"command","command":command}]}));
        }
    }
    Ok(())
}
fn opencode_config(v: &mut Value, exe: &str) -> Result<(), String> {
    // OpenCode 2 stores local servers in mcp.servers. Keep any existing
    // mcp.<name> or legacy maps untouched instead of converting them.
    child(child(v, "mcp")?, "servers")?["timecounter"] =
        json!({"type":"local","command":[exe,"mcp","opencode"],"enabled":true});
    Ok(())
}
fn codex_config(source: &str, exe: &str) -> Result<String, String> {
    let mut doc = source
        .parse::<DocumentMut>()
        .map_err(|e| format!("Invalid Codex TOML: {e}"))?;
    let mut parent = doc.as_table_mut();
    for name in ["mcp_servers", "timecounter"] {
        let item = parent
            .entry(name)
            .or_insert_with(|| Item::Table(Table::new()));
        parent = item
            .as_table_mut()
            .ok_or("Expected a table in Codex config.toml")?;
    }
    let mut args = Array::new();
    args.push("mcp");
    args.push("codex");
    parent["command"] = value(exe);
    parent["args"] = value(args);
    parent["enabled"] = value(true);
    Ok(doc.to_string())
}
fn plan(agent: &str) -> Result<Vec<(PathBuf, String)>, String> {
    let dir = agent_dir(agent)?;
    let cli = env::current_exe()
        .map_err(|e| e.to_string())?
        .with_file_name("TimeCounterCLI.exe");
    if !cli.is_file() {
        return Err("Keep TimeCounterCLI.exe next to TimeCounter.exe".into());
    }
    let exe = cli.to_str().ok_or("Unsupported executable path")?;
    let mut changes = Vec::new();
    let mut json_file = |path: PathBuf, before: Value, after: Value| {
        if before != after {
            changes.push((path, serde_json::to_string_pretty(&after).unwrap()))
        }
    };
    if agent == "claude" || agent == "codex" {
        let path = dir.join(if agent == "claude" {
            "settings.json"
        } else {
            "hooks.json"
        });
        let before = read(&path)?;
        let mut cfg = before.clone();
        hooks(&mut cfg, exe, agent)?;
        json_file(path, before, cfg);
    }
    match agent {
        "codex" => {
            let path = dir.join("config.toml");
            let before = text(&path)?;
            let after = codex_config(&before, exe)?;
            if before != after {
                changes.push((path, after))
            }
        }
        "claude" => {
            let path = if env::var_os("CLAUDE_CONFIG_DIR").is_some() {
                dir.join(".claude.json")
            } else {
                home()?.join(".claude.json")
            };
            let before = read(&path)?;
            let mut cfg = before.clone();
            child(&mut cfg, "mcpServers")?["timecounter"] =
                json!({"command":exe,"args":["mcp","claude"]});
            json_file(path, before, cfg);
        }
        "opencode" => {
            let path = dir.join("opencode.json");
            let before = read(&path)?;
            let mut cfg = before.clone();
            opencode_config(&mut cfg, exe)?;
            json_file(path, before, cfg);
            let path = dir.join("skills/timecounter/SKILL.md");
            let skill=format!("---\nname: timecounter\ndescription: Check, start and stop the local TimeCounter project timer and read usage totals.\n---\n\nUse TimeCounter MCP tools when available. Otherwise run the CLI in PowerShell.\n\n```powershell\n& '{0}' status\n& '{0}' projects\n& '{0}' start 'Task name' -p 'Project name'\n& '{0}' stop\n& '{0}' usage\n& '{0}' entries -n 10\n```\n\nCheck status first. Only change the timer at the user's request. Use an existing project name. For requested history corrections, list entries first, then use edit <id> --end now, add <task> --start <time> --end <time> -p <project> or delete <id>.\n",exe.replace('\'',"''"));
            let old = text(&path)?;
            if !old.is_empty() && !old.contains("Use TimeCounter MCP tools when available.") {
                return Err("A custom timecounter skill already exists. Kept it unchanged.".into());
            }
            if old != skill {
                changes.push((path, skill))
            }
        }
        _ => unreachable!(),
    }
    Ok(changes)
}
pub fn status() -> Vec<&'static str> {
    AGENTS
        .into_iter()
        .filter(|id| plan(id).is_ok_and(|p| p.is_empty()))
        .collect()
}
pub fn setup(agent: &str) -> Result<String, String> {
    for (path, body) in plan(agent)? {
        save(&path, &body)?
    }
    if agent == "opencode" {
        return Ok("opencode configured at mcp.servers.timecounter. Restart OpenCode; on 2.2.5 check a running service, because `opencode mcp list --standalone` can report an empty list while it bootstraps.".into());
    }
    Ok(format!(
        "{agent} configured. Restart the agent and review any hook prompts."
    ))
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn setup_is_repeatable() {
        let mut v = json!({"hooks":{"Stop":[{"hooks":[{"command":"custom"}]}]}});
        hooks(&mut v, r"C:\A B\TimeCounterCLI.exe", "claude").unwrap();
        let once = v.clone();
        hooks(&mut v, r"C:\A B\TimeCounterCLI.exe", "claude").unwrap();
        assert_eq!(once, v);
        assert_eq!(v["hooks"]["Stop"].as_array().unwrap().len(), 2);
        let first = codex_config("# saved\nmodel = 'demo'\n", "app.exe").unwrap();
        assert!(first.contains("# saved"));
        assert_eq!(codex_config(&first, "app.exe").unwrap(), first);
    }

    #[test]
    fn opencode_v2_server_keeps_existing_maps() {
        let mut v = json!({"model":"demo","mcp":{"legacy":{"type":"local","command":["old.exe"]}}});
        opencode_config(&mut v, r"C:\A B\TimeCounterCLI.exe").unwrap();
        opencode_config(&mut v, r"C:\A B\TimeCounterCLI.exe").unwrap();
        assert_eq!(v["model"], "demo");
        assert_eq!(v["mcp"]["legacy"]["command"][0], "old.exe");
        assert_eq!(
            v["mcp"]["servers"]["timecounter"]["command"][0],
            r"C:\A B\TimeCounterCLI.exe"
        );
        assert_eq!(v["mcp"]["servers"]["timecounter"]["enabled"], true);
    }
}

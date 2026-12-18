use serde_json::{json, Value};
use std::{
    io::Write,
    path::Path,
    process::{Command, Stdio},
};

// Never read or modify the developer's agent configuration.
fn cli(home: &Path, args: &[&str], input: &str) -> String {
    let mut child = Command::new(env!("CARGO_BIN_EXE_TimeCounterCLI"))
        .current_dir(home)
        .env("USERPROFILE", home)
        .env("APPDATA", home)
        .env("CODEX_HOME", home.join(".codex"))
        .env("XDG_CONFIG_HOME", home.join(".config"))
        .env_remove("CLAUDE_CONFIG_DIR")
        .args(args)
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .spawn()
        .unwrap();
    child
        .stdin
        .take()
        .unwrap()
        .write_all(input.as_bytes())
        .unwrap();
    let output = child.wait_with_output().unwrap();
    assert!(output.status.success());
    String::from_utf8(output.stdout).unwrap().trim().to_owned()
}

#[test]
fn agents_use_separate_config_and_cannot_stop_a_manual_timer() {
    let home = std::env::temp_dir().join(format!("TimeCounter test {}", std::process::id()));
    std::fs::create_dir(&home).unwrap();
    cli(&home, &["project", "add", "Studio"], "");
    cli(&home, &["start", "Review", "-p", "Studio"], "");
    for agent in ["claude", "codex", "opencode"] {
        cli(&home, &["setup", agent], "");
        cli(&home, &["setup", agent], "");
        if agent == "opencode" {
            let raw = std::fs::read_to_string(home.join(".config/opencode/opencode.json")).unwrap();
            let config: Value = serde_json::from_str(&raw).unwrap();
            assert_eq!(
                config["mcp"]["servers"]["timecounter"]["command"][1],
                "mcp"
            );
            assert!(home
                .join(".config/opencode/skills/timecounter/SKILL.md")
                .is_file());
        }
        let notify = json!({"jsonrpc":"2.0","method":"notifications/initialized"});
        let stop = json!({"jsonrpc":"2.0","id":1,"method":"tools/call",
            "params":{"name":"stop_timer","arguments":{}}});
        let output = cli(&home, &["mcp", agent], &format!("{notify}\n{stop}\n"));
        let reply: Value = serde_json::from_str(&output).unwrap();
        assert_eq!(reply["id"], 1);
        assert!(cli(&home, &["status"], "").contains("Review"));
    }
    assert_eq!(cli(&home, &["agents"], ""), "claude, codex, opencode");
    std::fs::remove_dir_all(home).unwrap();
}

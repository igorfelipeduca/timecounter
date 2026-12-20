use rusqlite::Connection;
use std::{io::Write, path::PathBuf, process::Command, process::Stdio};

struct Profile(PathBuf);
impl Profile {
    fn new(test: &str) -> Self {
        let path = std::env::temp_dir().join(format!(
            "tc-{test}-{}-{}",
            std::process::id(),
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        std::fs::create_dir_all(path.join("TimeCounter")).unwrap();
        Self(path)
    }
    fn db(&self) -> Connection {
        Connection::open(self.0.join("TimeCounter/timecounter.sqlite3")).unwrap()
    }
    fn run(&self, id: &str, args: &[&str], input: &str, success: bool) -> String {
        let mut command = Command::new(env!("CARGO_BIN_EXE_TimeCounterCLI"));
        command
            .env("APPDATA", &self.0)
            .env_remove("CLAUDE_CODE_SESSION_ID")
            .current_dir(&self.0);
        if !id.is_empty() {
            command.env("CLAUDE_CODE_SESSION_ID", id);
        }
        let mut child = command
            .args(args)
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .spawn()
            .unwrap();
        child
            .stdin
            .take()
            .unwrap()
            .write_all(input.as_bytes())
            .unwrap();
        let out = child.wait_with_output().unwrap();
        assert_eq!(
            out.status.success(),
            success,
            "{args:?}: {}",
            String::from_utf8_lossy(&out.stderr)
        );
        String::from_utf8(out.stdout).unwrap()
    }
    fn cli(&self, id: &str, args: &[&str]) -> String {
        self.run(id, args, "", true)
    }
    fn count(&self) -> i64 {
        self.db()
            .query_row("SELECT count(*) FROM entries WHERE end IS NULL", [], |r| {
                r.get(0)
            })
            .unwrap()
    }
}
impl Drop for Profile {
    fn drop(&mut self) {
        std::fs::remove_dir_all(&self.0).unwrap()
    }
}
#[test]
fn simultaneous_owners_and_hooks() {
    let p = Profile::new("parallel");
    p.cli("", &["project", "add", "Work"]);
    p.db()
        .execute("UPDATE projects SET path='C:\\Work'", [])
        .unwrap();
    p.cli("", &["start", "Review", "-p", "Work"]);
    p.run(
        "",
        &["hook", "claude"],
        r#"{"session_id":"a","cwd":"C:/Work/lib"}"#,
        true,
    );
    assert_eq!(p.count(), 1);
    for owner in ["a", "b"] {
        p.cli(owner, &["start", "Review", "-p", "Work"]);
    }
    assert_eq!(p.count(), 3);
    p.cli("a", &["start", "New", "-p", "Work"]);
    assert!(p.cli("a", &["status"]).starts_with("Counting New"));
    assert!(p.cli("b", &["status"]).starts_with("Counting Review"));
    p.run(
        "b",
        &["mcp", "claude"],
        r#"{"id":1,"method":"tools/call","params":{"name":"stop_timer","arguments":{}}}"#,
        true,
    );
    assert_eq!(p.count(), 2);
    p.cli("", &["stop"]);
    assert_eq!(p.count(), 1);
    p.cli("a", &["stop"]);
    p.run(
        "",
        &["hook", "claude"],
        r#"{"session_id":"a","cwd":"C:/elsewhere"}"#,
        true,
    );
    assert!(p.cli("a", &["status"]).starts_with("Counting New"));
}
#[test]
fn history_roundtrip_and_invalid_dates() {
    let p = Profile::new("history");
    p.cli("", &["project", "add", "Work"]);
    p.cli(
        "",
        &[
            "add",
            "Review",
            "--start",
            "2026-12-15 10:00",
            "--end",
            "11:05",
            "-p",
            "Work",
        ],
    );
    p.cli("", &["edit", "#1", "--task", "Done", "--end", "11:30"]);
    p.run("", &["edit", "1", "--end", "08:00"], "", false);
    let rows = p.cli("", &["entries", "-n", "1", "-p", "Work"]);
    assert!(rows.contains("11:30:00") && rows.contains("Done"));
    p.cli("", &["delete", "1"]);
    assert!(p.cli("", &["entries"]).is_empty());
}
#[test]
fn upgrade_preserves_running_session() {
    let p = Profile::new("upgrade");
    p.cli("", &["project", "add", "Work"]);
    p.cli("a", &["start", "Review", "-p", "Work"]);
    p.db()
        .execute_batch(
            "DROP INDEX one_running_timer; ALTER TABLE entries DROP COLUMN session;
 CREATE UNIQUE INDEX one_running_timer ON entries((1)) WHERE end IS NULL;
 INSERT INTO settings VALUES('active_agent_session','a'); PRAGMA user_version=4;",
        )
        .unwrap();
    p.cli("", &["start", "Personal", "-p", "Work"]);
    assert_eq!(p.count(), 2);
    assert!(p.cli("a", &["status"]).starts_with("Counting Review"));
    p.cli("a", &["stop"]);
    assert_eq!(p.count(), 1);
}

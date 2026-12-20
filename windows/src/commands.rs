use super::*;
use chrono::{NaiveDateTime, NaiveTime};
type ResultText = Result<String, String>;
fn err(e: rusqlite::Error) -> String {
    e.to_string()
}
fn write(c: &Connection) -> Result<Transaction<'_>, String> {
    Transaction::new_unchecked(c, rusqlite::TransactionBehavior::Immediate).map_err(err)
}
fn owner(agent: &str) -> String {
    if agent == "claude" || agent == "manual" {
        if let Ok(id) = std::env::var("CLAUDE_CODE_SESSION_ID") {
            if !id.trim().is_empty() {
                return format!("claude:{id}");
            }
        }
    }
    if agent == "manual" {
        String::new()
    } else {
        format!("{agent}:default")
    }
}
fn project_id(c: &Connection, name: &str) -> Result<i64, String> {
    if !name.is_empty() {
        return c
            .query_row(
                "SELECT id FROM projects WHERE name=? COLLATE NOCASE",
                [name],
                |r| r.get(0),
            )
            .optional()
            .map_err(err)?
            .ok_or_else(|| format!("Project '{name}' not found"));
    }
    let cwd = std::env::current_dir().map_err(|e| e.to_string())?;
    linked(c, &normalize_path(&cwd.to_string_lossy()))?.ok_or("Specify a project with -p".into())
}
fn linked(c: &Connection, cwd: &str) -> Result<Option<i64>, String> {
    let mut q = c
        .prepare("SELECT id,path FROM projects WHERE path<>'' ORDER BY length(path) DESC")
        .map_err(err)?;
    let mut rows = q.query([]).map_err(err)?;
    while let Some(row) = rows.next().map_err(err)? {
        let root = normalize_path(&row.get::<_, String>(1).map_err(err)?);
        if cwd == root || cwd.strip_prefix(&root).is_some_and(|v| v.starts_with('\\')) {
            return row.get(0).map(Some).map_err(err);
        }
    }
    Ok(None)
}
fn task(tx: &Transaction<'_>, pid: i64, name: &str) -> Result<i64, String> {
    let previous=tx.query_row("SELECT t.id,t.folder_id FROM tasks t LEFT JOIN entries e ON e.task_id=t.id WHERE t.project_id=? AND (?='' OR t.name=? COLLATE NOCASE) ORDER BY e.start DESC,e.id DESC LIMIT 1",params![pid,name,name],|r|r.get::<_,i64>(0)).optional().map_err(err)?;
    if let Some(id) = previous {
        return Ok(id);
    }
    let folder = tx.query_row(
        "SELECT t.folder_id FROM entries e JOIN tasks t ON t.id=e.task_id WHERE t.project_id=? ORDER BY e.start DESC,e.id DESC LIMIT 1",
        [pid], |r|r.get::<_,Option<i64>>(0)
    ).optional().map_err(err)?.flatten();
    ensure_task(
        tx,
        pid,
        folder,
        if name.is_empty() { "General" } else { name },
    )
}
pub(super) fn status(c: &Connection, agent: &str) -> ResultText {
    let mut q=c.prepare("SELECT p.name,t.name,e.start,e.source,e.session=?1 FROM entries e JOIN tasks t ON t.id=e.task_id JOIN projects p ON p.id=t.project_id WHERE e.end IS NULL ORDER BY 5 DESC,e.id").map_err(err)?;
    let mut rows = q.query([owner(agent)]).map_err(err)?;
    let mut lines = vec![];
    while let Some(r) = rows.next().map_err(err)? {
        let own: bool = r.get(4).map_err(err)?;
        if !own && lines.is_empty() {
            lines.push("Nothing is counting for this session".into())
        }
        let field = |i: usize| r.get::<_, String>(i).map_err(err);
        lines.push(format!(
            "{} {} in {} since {} ({})",
            if own { "Counting" } else { "Also counting" },
            field(1)?,
            field(0)?,
            field(2)?,
            field(3)?
        ));
    }
    Ok(if lines.is_empty() {
        "Nothing is counting".into()
    } else {
        lines.join("\n")
    })
}
pub(super) fn start(c: &Connection, name: &str, project: &str, agent: &str) -> ResultText {
    let tx = write(c)?;
    let session = owner(agent);
    let source = if session.starts_with("claude:") {
        "claude"
    } else {
        agent
    };
    let id = task(&tx, project_id(&tx, project)?, name.trim())?;
    let n = stamp();
    tx.execute(
        "UPDATE entries SET end=MAX(start,?) WHERE end IS NULL AND session=?",
        params![n, session],
    )
    .map_err(err)?;
    tx.execute(
        "INSERT INTO entries(task_id,start,source,last_activity,session) VALUES(?,?,?,?,?)",
        params![id, n, source, n, session],
    )
    .map_err(err)?;
    let result = status(&tx, agent)?;
    tx.commit().map_err(err)?;
    Ok(result)
}
pub(super) fn stop(c: &Connection, agent: &str) -> ResultText {
    let changed = c
        .execute(
            "UPDATE entries SET end=MAX(start,?) WHERE end IS NULL AND session=?",
            params![stamp(), owner(agent)],
        )
        .map_err(err)?;
    if changed == 0 {
        status(c, agent)
    } else {
        Ok("Timer stopped".into())
    }
}
pub(super) fn hook(c: &Connection, v: &Value, agent: &str) -> ResultText {
    let session = v["session_id"]
        .as_str()
        .filter(|id| !id.is_empty())
        .map(|id| format!("{agent}:{id}"))
        .unwrap_or_else(|| owner(agent));
    let event = v["hook_event_name"]
        .as_str()
        .or_else(|| v["event_name"].as_str())
        .unwrap_or("UserPromptSubmit");
    if !matches!(
        event,
        "UserPromptSubmit" | "PreToolUse" | "PostToolUse" | "Stop"
    ) {
        return Ok(String::new());
    }
    let tx = write(c)?;
    let n = stamp();
    let updated = tx
        .execute(
            "UPDATE entries SET last_activity=? WHERE session=? AND end IS NULL",
            params![n, session],
        )
        .map_err(err)?;
    if updated == 0 && event != "Stop" {
        let project = linked(&tx, &normalize_path(v["cwd"].as_str().unwrap_or("")))?;
        let manual=tx.query_row("SELECT EXISTS(SELECT 1 FROM entries e JOIN tasks t ON t.id=e.task_id WHERE e.session='' AND e.end IS NULL AND t.project_id=?)",[project],|r|r.get::<_,bool>(0)).map_err(err)?;
        if !manual {
            let last=tx.query_row("SELECT task_id FROM entries WHERE session=? ORDER BY start DESC,id DESC LIMIT 1",[&session],|r|r.get::<_,i64>(0)).optional().map_err(err)?;
            let id = match (last, project) {
                (Some(id), _) => id,
                (_, Some(pid)) => task(&tx, pid, "")?,
                _ => return Ok(String::new()),
            };
            tx.execute(
                "INSERT INTO entries(task_id,start,source,last_activity,session) VALUES(?,?,?,?,?)",
                params![id, n, agent, n, session],
            )
            .map_err(err)?;
        }
    }
    tx.commit().map_err(err)?;
    Ok(String::new())
}
fn parse(text: &str, base: &str) -> ResultText {
    let text = text.trim();
    if text.eq_ignore_ascii_case("now") {
        return Ok(stamp());
    }
    let fmt = "%Y-%m-%d %H:%M:%S";
    if let Ok(t) = chrono::DateTime::parse_from_rfc3339(text) {
        return Ok(t.with_timezone(&Local).format(fmt).to_string());
    }
    for format in [fmt, "%Y-%m-%d %H:%M", "%Y-%m-%dT%H:%M:%S", "%Y-%m-%dT%H:%M"] {
        if let Ok(t) = NaiveDateTime::parse_from_str(text, format) {
            return Ok(t.format(fmt).to_string());
        }
    }
    for format in ["%H:%M", "%H:%M:%S"] {
        if let Ok(t) = NaiveTime::parse_from_str(text, format) {
            return Ok(format!(
                "{} {}",
                base.get(..10).ok_or("Invalid entry date")?,
                t.format("%H:%M:%S")
            ));
        }
    }
    Err(format!("Invalid time: {text}"))
}
pub(super) fn history(c: &Connection, args: &[String]) -> ResultText {
    let cmd = args[0].as_str();
    let mut rest = vec![];
    let mut flags = std::collections::HashMap::new();
    let mut it = args[1..].iter();
    while let Some(word) = it.next() {
        let flag = match word.as_str() {
            "--project" => "-p",
            v => v,
        };
        if !flag.starts_with('-') {
            rest.push(flag);
            continue;
        }
        if !matches!(
            (cmd, flag),
            ("entries", "-p" | "-n")
                | ("edit" | "add", "--start" | "--end" | "-p")
                | ("edit", "--task")
        ) {
            return Err(format!("Unexpected option {flag}"));
        }
        let val = it
            .next()
            .filter(|v| !v.starts_with('-') && !v.trim().is_empty())
            .ok_or_else(|| format!("Missing value for {flag}"))?;
        if flags.insert(flag, val.trim()).is_some() {
            return Err(format!("Repeated option {flag}"));
        }
    }
    let project = flags.get("-p").copied();
    if cmd == "entries" {
        if !rest.is_empty() {
            return Err("Usage: entries [-p project] [-n count]".into());
        }
        if let Some(name) = project {
            let exists: bool = c
                .query_row("SELECT EXISTS(SELECT 1 FROM projects WHERE name=? COLLATE NOCASE)", [name], |r| r.get(0))
                .map_err(err)?;
            if !exists {
                return Err(format!("Project '{name}' not found"));
            }
        }
        let limit = flags
            .get("-n")
            .unwrap_or(&"10")
            .parse::<u32>()
            .map_err(|_| "Invalid count")?;
        let mut q=c.prepare("SELECT e.id,e.start,COALESCE(e.end,'now'),p.name,t.name,e.source FROM entries e JOIN tasks t ON t.id=e.task_id JOIN projects p ON p.id=t.project_id WHERE (?1 IS NULL OR p.name=?1 COLLATE NOCASE) ORDER BY e.start DESC,e.id DESC LIMIT ?2").map_err(err)?;
        let rows = q
            .query_map(params![project, limit], |r| {
                Ok(format!(
                    "#{}  {} -> {}  {} / {} ({})",
                    r.get::<_, i64>(0)?,
                    r.get::<_, String>(1)?,
                    r.get::<_, String>(2)?,
                    r.get::<_, String>(3)?,
                    r.get::<_, String>(4)?,
                    r.get::<_, String>(5)?
                ))
            })
            .map_err(err)?
            .collect::<Result<Vec<_>, _>>()
            .map_err(err)?;
        return Ok(rows.join("\n"));
    }
    let tx = write(c)?;
    let now = stamp();
    let msg = if cmd == "add" {
        let name = rest.join(" ");
        let name = name.trim();
        if name.is_empty() {
            return Err("Specify the task name".into());
        }
        let a = parse(flags.get("--start").ok_or("Missing --start")?, &now)?;
        let b = parse(flags.get("--end").ok_or("Missing --end")?, &a)?;
        if b <= a {
            return Err("End must follow start".into());
        }
        let tid = task(&tx, project_id(&tx, project.unwrap_or(""))?, name)?;
        tx.execute(
            "INSERT INTO entries(task_id,start,end) VALUES(?,?,?)",
            params![tid, a, b],
        )
        .map_err(err)?;
        format!("Added #{}", tx.last_insert_rowid())
    } else {
        if rest.len() != 1 {
            return Err("Specify exactly one entry number".into());
        }
        let id = rest[0]
            .trim_start_matches('#')
            .parse::<i64>()
            .map_err(|_| "Invalid entry number")?;
        let (old,end,tid,pid,name,folder)=tx.query_row("SELECT e.start,e.end,t.id,t.project_id,t.name,t.folder_id FROM entries e JOIN tasks t ON t.id=e.task_id WHERE e.id=?",[id],|r|Ok((r.get::<_,String>(0)?,r.get::<_,Option<String>>(1)?,r.get::<_,i64>(2)?,r.get::<_,i64>(3)?,r.get::<_,String>(4)?,r.get::<_,Option<i64>>(5)?))).optional().map_err(err)?.ok_or("Entry not found")?;
        if cmd == "delete" {
            tx.execute("DELETE FROM entries WHERE id=?", [id])
                .map_err(err)?;
            format!("Deleted #{id}")
        } else {
            if flags.is_empty() {
                return Err("Specify an edit".into());
            }
            let a = flags
                .get("--start")
                .map(|v| parse(v, &old))
                .transpose()?
                .unwrap_or(old);
            let b = flags
                .get("--end")
                .map(|v| parse(v, &a))
                .transpose()?
                .or(end);
            if b.as_ref().map_or(a > now, |e| e <= &a) {
                return Err("Invalid entry interval".into());
            }
            let dest = project
                .map(|v| project_id(&tx, v))
                .transpose()?
                .unwrap_or(pid);
            let tid = if dest != pid {
                task(&tx, dest, flags.get("--task").copied().unwrap_or(&name))?
            } else if let Some(new) = flags.get("--task") {
                ensure_task(&tx, pid, folder, new)?
            } else {
                tid
            };
            tx.execute(
                "UPDATE entries SET task_id=?,start=?,end=? WHERE id=?",
                params![tid, a, b, id],
            )
            .map_err(err)?;
            format!("Changed #{id}")
        }
    };
    tx.commit().map_err(err)?;
    Ok(msg)
}

//! Read local usage counters only. No prompt or response text leaves OpenCode.
use super::{match_project, now};
use rusqlite::{params, Connection, OpenFlags, OptionalExtension};
use std::{
    env,
    path::{Path, PathBuf},
};

fn path() -> Option<PathBuf> {
    let root = env::var_os("XDG_DATA_HOME")
        .map(PathBuf::from)
        .or_else(|| env::var_os("USERPROFILE").map(|p| PathBuf::from(p).join(".local/share")))?;
    Some(root.join("opencode/opencode.db"))
}

pub fn scan(c: &mut Connection, projects: &[(String, i64)]) -> rusqlite::Result<(usize, bool)> {
    let Some(file) = path().filter(|p| p.is_file()) else {
        return Ok((0, false));
    };
    scan_file(c, &file, projects)
}

/// Latest OpenCode message activity in a linked folder, as (project, epoch ms, cwd).
/// Read-only and bounded by `since_ms`; no prompt or response text is read.
pub fn activity(
    projects: &[(String, i64)],
    since_ms: i64,
) -> rusqlite::Result<Option<(i64, i64, String)>> {
    let Some(file) = path().filter(|p| p.is_file()) else {
        return Ok(None);
    };
    activity_file(&file, projects, since_ms)
}

fn activity_file(
    file: &Path,
    projects: &[(String, i64)],
    since_ms: i64,
) -> rusqlite::Result<Option<(i64, i64, String)>> {
    let source = Connection::open_with_flags(file, OpenFlags::SQLITE_OPEN_READ_ONLY)?;
    source.busy_timeout(std::time::Duration::from_millis(150))?;
    let v2: bool = source.query_row(
        "SELECT EXISTS(SELECT 1 FROM sqlite_master WHERE name='session_message')
          AND EXISTS(SELECT 1 FROM sqlite_master WHERE name='session_v2')",
        [],
        |r| r.get(0),
    )?;
    let query = if v2 {
        "SELECT s.directory,max(m.time_updated) FROM session_message m
         JOIN session_v2 s ON s.id=m.session_id
         WHERE m.time_updated>=? GROUP BY s.directory"
    } else {
        "SELECT s.directory,max(m.time_updated) FROM message m
         JOIN session s ON s.id=m.session_id
         WHERE m.time_updated>=? GROUP BY s.directory"
    };
    let mut stmt = source.prepare(query)?;
    let rows = stmt.query_map([since_ms], |r| {
        Ok((r.get::<_, String>(0)?, r.get::<_, i64>(1)?))
    })?;
    let mut latest: Option<(i64, i64, String)> = None;
    for row in rows {
        let (cwd, at) = row?;
        let Some(project) = match_project(projects, &cwd) else {
            continue;
        };
        if latest.as_ref().is_none_or(|(_, seen, _)| at > *seen) {
            latest = Some((project, at, cwd));
        }
    }
    Ok(latest)
}

fn scan_file(
    c: &mut Connection,
    file: &Path,
    projects: &[(String, i64)],
) -> rusqlite::Result<(usize, bool)> {
    let source = Connection::open_with_flags(file, OpenFlags::SQLITE_OPEN_READ_ONLY)?;
    source.busy_timeout(std::time::Duration::from_millis(150))?;
    let v2: bool = source.query_row(
        "SELECT EXISTS(SELECT 1 FROM sqlite_master WHERE name='session_message')",
        [],
        |r| r.get(0),
    )?;
    let (messages, sessions, filter) = if v2 {
        ("session_message", "session_v2", "m.type='assistant'")
    } else {
        (
            "message",
            "session",
            "json_extract(m.data,'$.role')='assistant'",
        )
    };
    let key = format!("opencode:{messages}:{}", file.display());
    let (mut cursor, mut pending) = c
        .query_row(
            "SELECT offset,state FROM usage_scan WHERE path=?",
            [&key],
            |r| Ok((r.get::<_, i64>(0)?, r.get::<_, String>(1)?)),
        )
        .optional()?
        .unwrap_or((0, "[]".into()));
    let last: i64 = source.query_row(
        &format!("SELECT coalesce(max(rowid),0) FROM {messages}"),
        [],
        |r| r.get(0),
    )?;
    if last < cursor {
        cursor = 0;
        pending = "[]".into()
    }
    if last == cursor && pending == "[]" {
        return Ok((0, false));
    }
    // Revisit unfinished assistant messages without walking the whole database.
    let query=format!("WITH batch AS (
        SELECT rowid AS rid FROM {messages} WHERE rowid>?1 ORDER BY rowid LIMIT 512
    ), selected AS (SELECT rid FROM batch UNION SELECT value FROM json_each(?2))
    SELECT m.rowid,m.id,s.directory,date(m.time_created/1000,'unixepoch','localtime'),
      coalesce(json_extract(m.data,'$.model.id'),json_extract(m.data,'$.modelID'),''),
      json_extract(m.data,'$.tokens.input'),coalesce(json_extract(m.data,'$.tokens.output'),0)+coalesce(json_extract(m.data,'$.tokens.reasoning'),0),
      coalesce(json_extract(m.data,'$.tokens.cache.read'),0)+coalesce(json_extract(m.data,'$.tokens.cache.write'),0),
      {filter},m.time_updated
      FROM selected JOIN {messages} m ON m.rowid=selected.rid JOIN {sessions} s ON s.id=m.session_id ORDER BY m.rowid");
    let mut stmt = source.prepare(&query)?;
    let mut rows = stmt.query(params![cursor, pending])?;
    let mut waiting = Vec::new();
    let mut added = 0;
    let tx = c.transaction()?;
    let today = chrono::Local::now().timestamp_millis();
    while let Some(row) = rows.next()? {
        let rid = row.get::<_, i64>(0)?;
        cursor = cursor.max(rid);
        if !row.get::<_, bool>(8)? {
            continue;
        }
        let cwd: String = row.get(2)?;
        let Some(project) = match_project(projects, &cwd) else {
            continue;
        };
        let input: Option<i64> = row.get(5)?;
        let output: i64 = row.get(6)?;
        let cached: i64 = row.get(7)?;
        if input.unwrap_or(0) + output + cached == 0 {
            if today - row.get::<_, i64>(9)? < 86_400_000 {
                waiting.push(rid)
            }
            continue;
        }
        let id = format!("opencode:{}", row.get::<_, String>(1)?);
        if tx.execute(
            "INSERT OR IGNORE INTO usage_seen(message_id,seen_at) VALUES (?,?)",
            params![id, now()],
        )? == 0
        {
            continue;
        }
        tx.execute("INSERT INTO usage(project_id,provider,model,day,input,output,cached,folder) VALUES(?,'OpenCode',?,?,?,?,?,?)",params![project,row.get::<_,String>(4)?,row.get::<_,String>(3)?,input.unwrap_or(0),output,cached,cwd])?;
        added += 1;
    }
    let more = cursor < last;
    tx.execute(
        "INSERT OR REPLACE INTO usage_scan(path,offset,state) VALUES(?,?,?)",
        params![key, cursor, serde_json::json!(waiting).to_string()],
    )?;
    tx.commit()?;
    Ok((added, more))
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn imported_once_after_stream_finishes() -> rusqlite::Result<()> {
        let tmp =
            env::temp_dir().join(format!("timecounter-{}-fixture.sqlite", std::process::id()));
        assert!(!tmp.exists());
        let src = Connection::open(&tmp)?;
        src.execute_batch(r#"CREATE TABLE session_v2(id,directory);
        CREATE TABLE session_message(id,session_id,type,time_created,time_updated,data);
        INSERT INTO session_v2 VALUES(1,'C:/Studio/api');
        INSERT INTO session_message VALUES('m1',1,'assistant',1704110400000,unixepoch()*1000,'{}')"#)?;
        let mut c = Connection::open_in_memory()?;
        c.execute_batch(
            "CREATE TABLE usage_scan(path PRIMARY KEY,offset,state);
        CREATE TABLE usage_seen(message_id PRIMARY KEY,seen_at);
        CREATE TABLE usage(project_id,provider,model,day,input,output,cached,folder)",
        )?;
        let roots = vec![(r"c:\studio".to_string(), 2)];
        assert_eq!(scan_file(&mut c, &tmp, &roots)?.0, 0);
        src.execute_batch(r#"UPDATE session_message SET data='{"model":{"id":"test"},"tokens":{"input":10,"output":4,"reasoning":3,"cache":{"read":5,"write":6}}}'"#)?;
        assert_eq!(scan_file(&mut c, &tmp, &roots)?.0, 1);
        c.execute("DELETE FROM usage_scan", [])?;
        assert_eq!(scan_file(&mut c, &tmp, &roots)?.0, 0);
        assert_eq!(
            c.query_row(
                "SELECT input+output+cached FROM usage WHERE project_id=2 AND model='test'",
                [],
                |r| r.get::<_, i64>(0)
            )?,
            28
        );
        drop(src);
        std::fs::remove_file(tmp).unwrap();
        Ok(())
    }

    #[test]
    fn activity_returns_latest_linked_message() -> rusqlite::Result<()> {
        let tmp =
            env::temp_dir().join(format!("timecounter-activity-{}.sqlite", std::process::id()));
        let _ = std::fs::remove_file(&tmp);
        let src = Connection::open(&tmp)?;
        src.execute_batch(
            r#"CREATE TABLE session_v2(id,directory);
        CREATE TABLE session_message(id,session_id,type,time_created,time_updated,data);
        INSERT INTO session_v2 VALUES(1,'C:/Studio/api'),(2,'C:/Other');
        INSERT INTO session_message VALUES('m1',1,'user',1000,2000,'{}');
        INSERT INTO session_message VALUES('m2',1,'assistant',3000,4000,'{}');
        INSERT INTO session_message VALUES('m3',2,'user',5000,6000,'{}')"#,
        )?;
        let roots = vec![(r"c:\studio".to_string(), 2)];
        assert_eq!(
            activity_file(&tmp, &roots, 0)?,
            Some((2, 4000, "C:/Studio/api".into()))
        );
        assert_eq!(activity_file(&tmp, &roots, 4500)?, None);
        drop(src);
        std::fs::remove_file(tmp).unwrap();
        Ok(())
    }
}

// Shared SQLite schema for the app and the CLI. Keeping one definition means the
// first CLI touch creates every index the app expects, so the first window does
// not stop to build them while the UI waits.
pub const SQL: &str = "CREATE TABLE IF NOT EXISTS projects(id INTEGER PRIMARY KEY,name TEXT NOT NULL UNIQUE,color TEXT NOT NULL DEFAULT 'blue',rate REAL NOT NULL DEFAULT 0,path TEXT NOT NULL DEFAULT '',created TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP);
      CREATE TABLE IF NOT EXISTS folders(id INTEGER PRIMARY KEY,project_id INTEGER NOT NULL REFERENCES projects(id) ON DELETE CASCADE,name TEXT NOT NULL,color TEXT,rate REAL,billable INTEGER NOT NULL DEFAULT 1,UNIQUE(project_id,name));
      CREATE TABLE IF NOT EXISTS tasks(id INTEGER PRIMARY KEY,project_id INTEGER NOT NULL REFERENCES projects(id) ON DELETE CASCADE,folder_id INTEGER REFERENCES folders(id) ON DELETE SET NULL,name TEXT NOT NULL,created TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,UNIQUE(project_id,folder_id,name));
      CREATE TABLE IF NOT EXISTS entries(id INTEGER PRIMARY KEY,task_id INTEGER NOT NULL REFERENCES tasks(id) ON DELETE CASCADE,start TEXT NOT NULL,end TEXT,source TEXT NOT NULL DEFAULT 'manual',last_activity TEXT,session TEXT NOT NULL DEFAULT '');
      CREATE UNIQUE INDEX IF NOT EXISTS one_running_timer ON entries(session) WHERE end IS NULL;
      CREATE INDEX IF NOT EXISTS entries_task_period ON entries(task_id,start);
      CREATE INDEX IF NOT EXISTS entries_start ON entries(start);
      CREATE INDEX IF NOT EXISTS entries_carryover ON entries(start)
        WHERE end IS NULL OR substr(start, 1, 10) <> substr(end, 1, 10);
      CREATE TABLE IF NOT EXISTS usage(id INTEGER PRIMARY KEY,project_id INTEGER NOT NULL REFERENCES projects(id) ON DELETE CASCADE,provider TEXT NOT NULL,model TEXT NOT NULL DEFAULT '',day TEXT NOT NULL,input INTEGER NOT NULL DEFAULT 0,output INTEGER NOT NULL DEFAULT 0,cached INTEGER NOT NULL DEFAULT 0,folder TEXT NOT NULL DEFAULT '');
      CREATE INDEX IF NOT EXISTS usage_day ON usage(day,project_id);
      CREATE TABLE IF NOT EXISTS usage_scan(path TEXT PRIMARY KEY,offset INTEGER NOT NULL DEFAULT 0,state TEXT NOT NULL DEFAULT '{}');
      CREATE TABLE IF NOT EXISTS usage_seen(message_id TEXT PRIMARY KEY,seen_at TEXT NOT NULL);
      CREATE TABLE IF NOT EXISTS settings(key TEXT PRIMARY KEY,value TEXT NOT NULL);
      INSERT OR IGNORE INTO settings(key,value) VALUES('theme','system'),('currency','USD'),('language','en'),('idle_minutes','10'),('zoom','1'),('contrast','0'),('reduce_transparency','0'),('opencode_timer','0');
      CREATE TABLE IF NOT EXISTS changes(seq INTEGER PRIMARY KEY AUTOINCREMENT,entity TEXT NOT NULL,op TEXT NOT NULL,row_id INTEGER NOT NULL);
      CREATE INDEX IF NOT EXISTS changes_entity ON changes(entity,row_id);
      CREATE TRIGGER IF NOT EXISTS entries_change_i AFTER INSERT ON entries BEGIN INSERT INTO changes(entity,op,row_id) VALUES('entry','i',new.id); DELETE FROM changes WHERE seq <= (SELECT max(seq)-100 FROM changes); END;
      CREATE TRIGGER IF NOT EXISTS entries_change_u AFTER UPDATE ON entries BEGIN INSERT INTO changes(entity,op,row_id) VALUES('entry','u',new.id); DELETE FROM changes WHERE seq <= (SELECT max(seq)-100 FROM changes); END;
      CREATE TRIGGER IF NOT EXISTS entries_change_d AFTER DELETE ON entries BEGIN INSERT INTO changes(entity,op,row_id) VALUES('entry','d',old.id); DELETE FROM changes WHERE seq <= (SELECT max(seq)-100 FROM changes); END;
      CREATE TRIGGER IF NOT EXISTS projects_change_i AFTER INSERT ON projects BEGIN INSERT INTO changes(entity,op,row_id) VALUES('project','i',new.id); DELETE FROM changes WHERE seq <= (SELECT max(seq)-100 FROM changes); END;
      CREATE TRIGGER IF NOT EXISTS projects_change_u AFTER UPDATE ON projects BEGIN INSERT INTO changes(entity,op,row_id) VALUES('project','u',new.id); DELETE FROM changes WHERE seq <= (SELECT max(seq)-100 FROM changes); END;
      CREATE TRIGGER IF NOT EXISTS projects_change_d AFTER DELETE ON projects BEGIN INSERT INTO changes(entity,op,row_id) VALUES('project','d',old.id); DELETE FROM changes WHERE seq <= (SELECT max(seq)-100 FROM changes); END;
      CREATE TRIGGER IF NOT EXISTS folders_change_i AFTER INSERT ON folders BEGIN INSERT INTO changes(entity,op,row_id) VALUES('folder','i',new.id); DELETE FROM changes WHERE seq <= (SELECT max(seq)-100 FROM changes); END;
      CREATE TRIGGER IF NOT EXISTS folders_change_u AFTER UPDATE ON folders BEGIN INSERT INTO changes(entity,op,row_id) VALUES('folder','u',new.id); DELETE FROM changes WHERE seq <= (SELECT max(seq)-100 FROM changes); END;
      CREATE TRIGGER IF NOT EXISTS folders_change_d AFTER DELETE ON folders BEGIN INSERT INTO changes(entity,op,row_id) VALUES('folder','d',old.id); DELETE FROM changes WHERE seq <= (SELECT max(seq)-100 FROM changes); END;
      CREATE TRIGGER IF NOT EXISTS tasks_change_i AFTER INSERT ON tasks BEGIN INSERT INTO changes(entity,op,row_id) VALUES('task','i',new.id); DELETE FROM changes WHERE seq <= (SELECT max(seq)-100 FROM changes); END;
      CREATE TRIGGER IF NOT EXISTS tasks_change_u AFTER UPDATE ON tasks BEGIN INSERT INTO changes(entity,op,row_id) VALUES('task','u',new.id); DELETE FROM changes WHERE seq <= (SELECT max(seq)-100 FROM changes); END;
      CREATE TRIGGER IF NOT EXISTS tasks_change_d AFTER DELETE ON tasks BEGIN INSERT INTO changes(entity,op,row_id) VALUES('task','d',old.id); DELETE FROM changes WHERE seq <= (SELECT max(seq)-100 FROM changes); END;
      CREATE TRIGGER IF NOT EXISTS settings_change_i AFTER INSERT ON settings WHEN new.key NOT IN ('opencode_activity_cursor','opencode_activity_entry','active_agent_session') BEGIN INSERT INTO changes(entity,op,row_id) VALUES('setting','i',0); DELETE FROM changes WHERE seq <= (SELECT max(seq)-100 FROM changes); END;
      CREATE TRIGGER IF NOT EXISTS settings_change_u AFTER UPDATE ON settings WHEN new.key NOT IN ('opencode_activity_cursor','opencode_activity_entry','active_agent_session') BEGIN INSERT INTO changes(entity,op,row_id) VALUES('setting','u',0); DELETE FROM changes WHERE seq <= (SELECT max(seq)-100 FROM changes); END;
      CREATE TRIGGER IF NOT EXISTS settings_change_d AFTER DELETE ON settings WHEN old.key NOT IN ('opencode_activity_cursor','opencode_activity_entry','active_agent_session') BEGIN INSERT INTO changes(entity,op,row_id) VALUES('setting','d',0); DELETE FROM changes WHERE seq <= (SELECT max(seq)-100 FROM changes); END;
      CREATE TRIGGER IF NOT EXISTS usage_change_i AFTER INSERT ON usage BEGIN INSERT INTO changes(entity,op,row_id) VALUES('usage','i',new.id); DELETE FROM changes WHERE seq <= (SELECT max(seq)-100 FROM changes); END;
      CREATE TRIGGER IF NOT EXISTS usage_change_u AFTER UPDATE ON usage BEGIN INSERT INTO changes(entity,op,row_id) VALUES('usage','u',new.id); DELETE FROM changes WHERE seq <= (SELECT max(seq)-100 FROM changes); END;
      CREATE TRIGGER IF NOT EXISTS usage_change_d AFTER DELETE ON usage BEGIN INSERT INTO changes(entity,op,row_id) VALUES('usage','d',old.id); DELETE FROM changes WHERE seq <= (SELECT max(seq)-100 FROM changes); END;";

pub const VERSION: i32 = 5;

pub fn ready(c: &rusqlite::Connection) -> bool {
    version(c) >= VERSION
}

fn version(c: &rusqlite::Connection) -> i32 {
    c.pragma_query_value(None, "user_version", |r| r.get::<_, i32>(0))
        .unwrap_or(0)
}

pub fn init(c: &rusqlite::Connection) -> Result<(), String> {
    // v1 used a wider (task_id,start,end) index. Rebuild it once without the
    // redundant end column so the index stays smaller with the same lookups.
    if version(c) < 2 {
        c.execute_batch("DROP INDEX IF EXISTS entries_task_period;")
            .map_err(|e| e.to_string())?;
    }
    if version(c) < 4 {
        c.execute_batch("DROP TRIGGER IF EXISTS settings_change_i; DROP TRIGGER IF EXISTS settings_change_u; DROP TRIGGER IF EXISTS settings_change_d;")
            .map_err(|e| e.to_string())?;
    }
    let migrate:bool = c.query_row("SELECT EXISTS(SELECT 1 FROM pragma_table_info('entries')) AND NOT EXISTS(SELECT 1 FROM pragma_table_info('entries') WHERE name='session')", [], |r|r.get(0)).map_err(|e|e.to_string())?;
    if migrate {
        c.execute_batch("DROP INDEX IF EXISTS one_running_timer;
            ALTER TABLE entries ADD COLUMN session TEXT NOT NULL DEFAULT '';")
            .map_err(|e|e.to_string())?;
    }
    c.execute_batch(SQL).map_err(|e| e.to_string())?;
    if migrate && c.query_row("SELECT EXISTS(SELECT 1 FROM pragma_table_info('entries') WHERE name='source')",[],|r|r.get::<_,bool>(0)).map_err(|e|e.to_string())? {
        c.execute_batch("UPDATE entries SET session=source||':'||COALESCE((SELECT NULLIF(value,'') FROM settings WHERE key='active_agent_session'),'default')
            WHERE end IS NULL AND source IN ('claude','codex');
            DELETE FROM settings WHERE key='active_agent_session';").map_err(|e|e.to_string())?;
    }
    let has_folder: bool = c
        .query_row(
            "SELECT EXISTS(SELECT 1 FROM pragma_table_info('usage') WHERE name='folder')",
            [],
            |r| r.get(0),
        )
        .unwrap_or(false);
    if !has_folder {
        c.execute("ALTER TABLE usage ADD COLUMN folder TEXT NOT NULL DEFAULT ''", [])
            .map_err(|e| e.to_string())?;
    }
    c.pragma_update(None, "user_version", VERSION)
        .map_err(|e| e.to_string())?;
    Ok(())
}

/// Reuse an initialized database as-is. A brand-new or pre-migration database is
/// upgraded once: WAL first (it is persistent), then schema and indexes in one
/// transaction so the first write does not publish half a schema.
/// Keep the WAL after the last connection closes. SQLite otherwise checkpoints
/// and fsyncs the whole change on every close of a one-shot CLI connection,
/// repeating work that the next reader or the auto-checkpoint will do anyway.
pub fn persist_wal(c: &rusqlite::Connection) {
    let mut on: core::ffi::c_int = 1;
    unsafe {
        rusqlite::ffi::sqlite3_file_control(
            c.handle(),
            c"main".as_ptr(),
            rusqlite::ffi::SQLITE_FCNTL_PERSIST_WAL,
            &mut on as *mut _ as *mut core::ffi::c_void,
        );
    }
}

pub fn ensure(c: &rusqlite::Connection) -> Result<bool, String> {
    if ready(c) {
        return Ok(false);
    }
    c.execute_batch("PRAGMA journal_mode=WAL;").map_err(|e| e.to_string())?;
    let tx = rusqlite::Transaction::new_unchecked(c, rusqlite::TransactionBehavior::Immediate).map_err(|e| e.to_string())?;
    init(&tx)?;
    tx.commit().map_err(|e| e.to_string())?;
    Ok(true)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn schema_is_versioned_and_idempotent() {
        let c = rusqlite::Connection::open_in_memory().unwrap();
        assert!(ensure(&c).unwrap());
        assert!(ready(&c));
        assert!(!ensure(&c).unwrap(), "an initialized database is not rewritten");
        let indexes: Vec<String> = c
            .prepare("SELECT name FROM sqlite_master WHERE type='index' AND sql IS NOT NULL ORDER BY name")
            .unwrap()
            .query_map([], |r| r.get(0))
            .unwrap()
            .map(Result::unwrap)
            .collect();
        for name in ["entries_carryover","entries_start","entries_task_period","one_running_timer","usage_day"] {
            assert!(indexes.iter().any(|i| i == name), "missing index {name}");
        }
        let cols: Vec<String> = c
            .prepare("SELECT name FROM pragma_index_info('entries_task_period')")
            .unwrap()
            .query_map([], |r| r.get(0))
            .unwrap()
            .map(Result::unwrap)
            .collect();
        assert_eq!(cols, ["task_id", "start"], "redundant end column is gone");
        let theme: String = c.query_row("SELECT value FROM settings WHERE key='theme'", [], |r| r.get(0)).unwrap();
        assert_eq!(theme, "system");
        c.execute("INSERT INTO projects(id,name) VALUES(1,'Work')", []).unwrap();
        c.execute("INSERT INTO tasks(id,project_id,name) VALUES(1,1,'General')", []).unwrap();
        c.execute("INSERT INTO entries(task_id,start,end) VALUES(1,'2026-01-01 00:00:00','2026-01-01 00:10:00')", []).unwrap();
        let seq: i64 = c.query_row("SELECT MAX(seq) FROM changes WHERE entity='entry'", [], |r| r.get(0)).unwrap();
        assert!(seq > 0, "entry writes feed the UI change log");
    }

    #[test]
    fn sqlite_connection_default_is_full_sync() {
        let c = rusqlite::Connection::open_in_memory().unwrap();
        let level: i32 = c.pragma_query_value(None, "synchronous", |r| r.get(0)).unwrap();
        assert_eq!(level, 2, "FULL is the durability level the CLI relies on");
    }

    #[test]
    fn old_wide_index_is_rebuilt_once() {
        let c = rusqlite::Connection::open_in_memory().unwrap();
        c.execute_batch("CREATE TABLE entries(id INTEGER PRIMARY KEY,task_id INTEGER,start TEXT,end TEXT);CREATE INDEX entries_task_period ON entries(task_id,start,end);PRAGMA user_version=1;").unwrap();
        assert!(ensure(&c).unwrap());
        assert!(ready(&c));
        let cols: Vec<String> = c
            .prepare("SELECT name FROM pragma_index_info('entries_task_period')")
            .unwrap()
            .query_map([], |r| r.get(0))
            .unwrap()
            .map(Result::unwrap)
            .collect();
        assert_eq!(cols, ["task_id", "start"]);
    }
}

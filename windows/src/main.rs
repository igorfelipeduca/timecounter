#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]
mod integrations;
mod opencode;
use chrono::{Datelike, Duration, Local, NaiveDate, NaiveDateTime, TimeZone};
use rusqlite::{params, Connection, OptionalExtension, Transaction};
use serde::Serialize;
use std::{collections::hash_map::DefaultHasher, fs::{self,File}, hash::{Hash,Hasher}, io::{Read,Seek,SeekFrom}, path::{Path, PathBuf}, sync::atomic::{AtomicBool,Ordering}, time::Duration as StdDuration};
use tauri::{menu::{Menu, MenuItem}, tray::{MouseButton, MouseButtonState, TrayIconBuilder, TrayIconEvent}, Emitter, Manager, RunEvent, WebviewUrl, WebviewWindowBuilder};
static EXIT_FROM_TRAY:AtomicBool=AtomicBool::new(false);
static USAGE_SCAN_RUNNING:AtomicBool=AtomicBool::new(false);
static USAGE_SCAN_REQUESTED:AtomicBool=AtomicBool::new(false);

fn data_root() -> PathBuf {
    std::env::var_os("APPDATA").map(PathBuf::from).unwrap_or_else(std::env::temp_dir).join("TimeCounter")
}
fn db_path() -> PathBuf { data_root().join("timecounter.sqlite3") }
fn db() -> Result<Connection, String> {
    fs::create_dir_all(data_root()).map_err(|e| e.to_string())?;
    let c = Connection::open(db_path()).map_err(|e| e.to_string())?;
    c.busy_timeout(StdDuration::from_secs(6)).map_err(|e| e.to_string())?;
    c.execute_batch("PRAGMA journal_mode=WAL; PRAGMA foreign_keys=ON; PRAGMA synchronous=NORMAL;
      CREATE TABLE IF NOT EXISTS projects(id INTEGER PRIMARY KEY,name TEXT NOT NULL UNIQUE,color TEXT NOT NULL DEFAULT 'blue',rate REAL NOT NULL DEFAULT 0,path TEXT NOT NULL DEFAULT '',created TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP);
      CREATE TABLE IF NOT EXISTS folders(id INTEGER PRIMARY KEY,project_id INTEGER NOT NULL REFERENCES projects(id) ON DELETE CASCADE,name TEXT NOT NULL,color TEXT,rate REAL,billable INTEGER NOT NULL DEFAULT 1,UNIQUE(project_id,name));
      CREATE TABLE IF NOT EXISTS tasks(id INTEGER PRIMARY KEY,project_id INTEGER NOT NULL REFERENCES projects(id) ON DELETE CASCADE,folder_id INTEGER REFERENCES folders(id) ON DELETE SET NULL,name TEXT NOT NULL,created TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,UNIQUE(project_id,folder_id,name));
      CREATE TABLE IF NOT EXISTS entries(id INTEGER PRIMARY KEY,task_id INTEGER NOT NULL REFERENCES tasks(id) ON DELETE CASCADE,start TEXT NOT NULL,end TEXT,source TEXT NOT NULL DEFAULT 'manual',last_activity TEXT);
      CREATE UNIQUE INDEX IF NOT EXISTS one_running_timer ON entries((1)) WHERE end IS NULL;
      CREATE INDEX IF NOT EXISTS entries_task_period ON entries(task_id,start,end);
      CREATE INDEX IF NOT EXISTS entries_start ON entries(start);
      CREATE TABLE IF NOT EXISTS usage(id INTEGER PRIMARY KEY,project_id INTEGER NOT NULL REFERENCES projects(id) ON DELETE CASCADE,provider TEXT NOT NULL,model TEXT NOT NULL DEFAULT '',day TEXT NOT NULL,input INTEGER NOT NULL DEFAULT 0,output INTEGER NOT NULL DEFAULT 0,cached INTEGER NOT NULL DEFAULT 0,folder TEXT NOT NULL DEFAULT '');
      CREATE INDEX IF NOT EXISTS usage_day ON usage(day,project_id);
      CREATE TABLE IF NOT EXISTS usage_scan(path TEXT PRIMARY KEY,offset INTEGER NOT NULL DEFAULT 0,state TEXT NOT NULL DEFAULT '{}');
      CREATE TABLE IF NOT EXISTS usage_seen(message_id TEXT PRIMARY KEY,seen_at TEXT NOT NULL);
      CREATE TABLE IF NOT EXISTS settings(key TEXT PRIMARY KEY,value TEXT NOT NULL);
      INSERT OR IGNORE INTO settings(key,value) VALUES('theme','system'),('currency','USD'),('language','en'),('idle_minutes','10'),('zoom','1'),('contrast','0'),('reduce_transparency','0'),('opencode_timer','0');")
        .map_err(|e| e.to_string())?;
    let usage_folder:bool=c.query_row("SELECT EXISTS(SELECT 1 FROM pragma_table_info('usage') WHERE name='folder')",[],|r|r.get(0)).unwrap_or(false);
    if !usage_folder{c.execute("ALTER TABLE usage ADD COLUMN folder TEXT NOT NULL DEFAULT ''",[]).map_err(|e|e.to_string())?;}
    Ok(c)
}
fn now() -> String { Local::now().format("%Y-%m-%d %H:%M:%S").to_string() }
fn dt(s: &str) -> Option<NaiveDateTime> { NaiveDateTime::parse_from_str(s, "%Y-%m-%d %H:%M:%S").ok().or_else(|| NaiveDateTime::parse_from_str(s, "%Y-%m-%dT%H:%M:%S").ok()) }
fn seconds(start: &str, end: Option<&str>) -> i64 { dt(start).map(|a| (end.and_then(dt).unwrap_or_else(||Local::now().naive_local()) - a).num_seconds().max(0)).unwrap_or(0) }
fn clamp_entry(start: String, end: Option<String>) -> Result<(String, Option<String>), String> {
    let start = dt(&start).ok_or("Invalid start date/time")?;
    if let Some(end) = end { let end = dt(&end).ok_or("Invalid end date/time")?; if end <= start { return Err("End must be after start".into()); } Ok((start.format("%Y-%m-%d %H:%M:%S").to_string(), Some(end.format("%Y-%m-%d %H:%M:%S").to_string()))) }
    else { Ok((start.format("%Y-%m-%d %H:%M:%S").to_string(), None)) }
}

#[derive(Serialize, Clone)] struct Project { id:i64,name:String,color:String,rate:f64,path:String,seconds:i64,amount:f64,folders:Vec<Folder>,tasks:Vec<Task> }
#[derive(Serialize, Clone)] struct Folder { id:i64,project_id:i64,name:String,color:Option<String>,rate:Option<f64>,billable:bool,seconds:i64,amount:f64,tasks:Vec<Task> }
#[derive(Serialize, Clone)] struct Task { id:i64,project_id:i64,folder_id:Option<i64>,name:String,project:String,color:String,folder:Option<String>,running:bool,source:String,seconds:i64,rate:f64,amount:f64 }
#[derive(Serialize, Clone)] struct Entry { id:i64,task_id:i64,task:String,project:String,color:String,folder:Option<String>,start:String,end:Option<String>,seconds:i64,rate:f64,amount:f64,source:String }
#[derive(Serialize, Clone)] struct Usage { project:String,provider:String,model:String,input:i64,output:i64,cached:i64,total:i64 }
#[derive(Serialize)] struct Snapshot { projects:Vec<Project>,tasks:Vec<Task>,entries:Vec<Entry>,usage:Vec<Usage>,running:Option<Entry>,start:String,end:String,settings:Settings }
#[derive(Serialize,Clone)] struct Settings { theme:String,currency:String,language:String,idle_minutes:i64,zoom:f64,contrast:bool,reduce_transparency:bool,opencode_timer:bool }
fn setting(c:&Connection,key:&str,default:&str)->String { c.query_row("SELECT value FROM settings WHERE key=?",[key],|r|r.get(0)).unwrap_or(default.into()) }
fn read_settings(c:&Connection)->Settings { Settings { theme:setting(c,"theme","system"),currency:setting(c,"currency","USD"),language:setting(c,"language","en"),idle_minutes:setting(c,"idle_minutes","10").parse().unwrap_or(10).clamp(1,240),zoom:setting(c,"zoom","1").parse::<f64>().unwrap_or(1.0).clamp(0.8,1.5),contrast:setting(c,"contrast","0")=="1",reduce_transparency:setting(c,"reduce_transparency","0")=="1",opencode_timer:setting(c,"opencode_timer","0")=="1" } }
fn range_default() -> (String,String) { let n=Local::now().naive_local().date(); let a=NaiveDate::from_ymd_opt(n.year(),n.month(),1).unwrap();let b=if n.month()==12{NaiveDate::from_ymd_opt(n.year()+1,1,1).unwrap()}else{NaiveDate::from_ymd_opt(n.year(),n.month()+1,1).unwrap()};(format!("{a} 00:00:00"),format!("{b} 00:00:00")) }
fn range_or_default(start:Option<String>,end:Option<String>)->(String,String){let(d1,d2)=range_default();(start.unwrap_or(d1),end.unwrap_or(d2))}
fn all_tasks(c:&Connection)->Result<Vec<Task>,String>{let mut q=c.prepare("SELECT t.id,t.project_id,t.folder_id,t.name,p.name,COALESCE(f.color,p.color),f.name,EXISTS(SELECT 1 FROM entries x WHERE x.task_id=t.id AND x.end IS NULL),COALESCE((SELECT source FROM entries x WHERE x.task_id=t.id AND x.end IS NULL),'manual'),0.0,CASE WHEN COALESCE(f.billable,1)=0 THEN 0 ELSE COALESCE(f.rate,p.rate,0) END FROM tasks t JOIN projects p ON p.id=t.project_id LEFT JOIN folders f ON f.id=t.folder_id ORDER BY p.name,f.name,t.name").map_err(|e|e.to_string())?;let rows=q.query_map([],|r|{let s=r.get::<_,f64>(9)?.round() as i64;let rate=r.get::<_,f64>(10)?;Ok(Task{id:r.get(0)?,project_id:r.get(1)?,folder_id:r.get(2)?,name:r.get(3)?,project:r.get(4)?,color:r.get(5)?,folder:r.get(6)?,running:r.get(7)?,source:r.get(8)?,seconds:s,rate,amount:s as f64/3600.0*rate})}).map_err(|e|e.to_string())?;rows.collect::<Result<Vec<_>,_>>().map_err(|e|e.to_string())}
fn all_entries(c:&Connection,start:&str,end:&str)->Result<Vec<Entry>,String>{let current=now();let mut q=c.prepare("SELECT e.id,t.id,t.name,p.name,COALESCE(f.color,p.color),f.name,e.start,e.end,CASE WHEN COALESCE(f.billable,1)=0 THEN 0 ELSE COALESCE(f.rate,p.rate,0) END,e.source FROM entries e JOIN tasks t ON t.id=e.task_id JOIN projects p ON p.id=t.project_id LEFT JOIN folders f ON f.id=t.folder_id WHERE COALESCE(e.end,datetime('now','localtime'))>? AND e.start<? ORDER BY e.start DESC").map_err(|e|e.to_string())?;let rows=q.query_map(params![start,end],|r|{let s:String=r.get(6)?;let e:Option<String>=r.get(7)?;let rate:f64=r.get(8)?;let seconds=seconds(s.as_str().max(start),Some(e.as_deref().unwrap_or(&current).min(end)));Ok(Entry{id:r.get(0)?,task_id:r.get(1)?,task:r.get(2)?,project:r.get(3)?,color:r.get(4)?,folder:r.get(5)?,start:s,end:e,seconds,rate,amount:seconds as f64/3600.0*rate,source:r.get(9)?})}).map_err(|e|e.to_string())?;rows.collect::<Result<Vec<_>,_>>().map_err(|e|e.to_string())}
fn hierarchy(c:&Connection,tasks:&[Task])->Result<Vec<Project>,String>{let mut pq=c.prepare("SELECT id,name,color,rate,path FROM projects ORDER BY name COLLATE NOCASE").map_err(|e|e.to_string())?;let raw=pq.query_map([],|r|Ok((r.get::<_,i64>(0)?,r.get::<_,String>(1)?,r.get::<_,String>(2)?,r.get::<_,f64>(3)?,r.get::<_,String>(4)?))).map_err(|e|e.to_string())?.collect::<Result<Vec<_>,_>>().map_err(|e|e.to_string())?;let mut result=Vec::new();for(id,name,color,rate,path)in raw{let pt:Vec<Task>=tasks.iter().filter(|t|t.project_id==id).cloned().collect();let seconds=pt.iter().map(|t|t.seconds).sum::<i64>();let mut fq=c.prepare("SELECT id,name,color,rate,billable FROM folders WHERE project_id=? ORDER BY name COLLATE NOCASE").map_err(|e|e.to_string())?;let folders_raw=fq.query_map([id],|r|Ok((r.get::<_,i64>(0)?,r.get::<_,String>(1)?,r.get::<_,Option<String>>(2)?,r.get::<_,Option<f64>>(3)?,r.get::<_,bool>(4)?))).map_err(|e|e.to_string())?.collect::<Result<Vec<_>,_>>().map_err(|e|e.to_string())?;let folders=folders_raw.into_iter().map(|(fid,fnm,fc,fr,fb)|{let ft:Vec<Task>=pt.iter().filter(|t|t.folder_id==Some(fid)).cloned().collect();let s=ft.iter().map(|t|t.seconds).sum::<i64>();Folder{id:fid,project_id:id,name:fnm,color:fc,rate:fr,billable:fb,seconds:s,amount:ft.iter().map(|t|t.amount).sum(),tasks:ft}}).collect();result.push(Project{id,name,color,rate,path,seconds,amount:pt.iter().map(|t|t.amount).sum(),folders,tasks:pt.into_iter().filter(|t|t.folder_id.is_none()).collect()});}Ok(result)}
fn usages(c:&Connection,start:&str,end:&str)->Result<Vec<Usage>,String>{let mut q=c.prepare("SELECT p.name,u.provider,u.model,SUM(u.input),SUM(u.output),SUM(u.cached) FROM usage u JOIN projects p ON p.id=u.project_id WHERE u.day>=substr(?,1,10) AND u.day<substr(?,1,10) GROUP BY p.id,u.provider,u.model ORDER BY p.name,u.provider,u.model").map_err(|e|e.to_string())?;let rows=q.query_map(params![start,end],|r|{let i=r.get(3)?;let o=r.get(4)?;let ca=r.get(5)?;Ok(Usage{project:r.get(0)?,provider:r.get(1)?,model:r.get(2)?,input:i,output:o,cached:ca,total:i+o+ca})}).map_err(|e|e.to_string())?;rows.collect::<Result<Vec<_>,_>>().map_err(|e|e.to_string())}
#[tauri::command]
async fn snapshot(start:Option<String>,end:Option<String>)->Result<Snapshot,String>{
    let (a,b)=range_or_default(start,end);
    let mut c=db()?;
    let tx=c.transaction().map_err(|e|e.to_string())?;
    let mut tasks=all_tasks(&tx)?;
    let entries=all_entries(&tx,&a,&b)?;
    let mut totals=std::collections::HashMap::new();
    for entry in &entries {
        *totals.entry(entry.task_id).or_insert(0i64)+=entry.seconds;
    }
    for task in &mut tasks {
        task.seconds=totals.get(&task.id).copied().unwrap_or_default();
        task.amount=task.seconds as f64*task.rate/3600.0;
    }
    // The tray clock remains global even while browsing another period.
    let running=if let Some(t)=tasks.iter().find(|t|t.running){
        tx.query_row("SELECT id,start,source FROM entries WHERE end IS NULL",[],|r|{
            let start:String=r.get(1)?;
            let seconds=seconds(&start,None);
            Ok(Entry{id:r.get(0)?,task_id:t.id,task:t.name.clone(),project:t.project.clone(),
                folder:t.folder.clone(),color:t.color.clone(),start,end:None,seconds,
                rate:t.rate,amount:seconds as f64*t.rate/3600.0,source:r.get(2)?})
        }).optional().map_err(|e|e.to_string())?
    }else{None};
    let projects=hierarchy(&tx,&tasks)?;
    let usage=usages(&tx,&a,&b)?;
    let settings=read_settings(&tx);
    Ok(Snapshot{projects,tasks,entries,usage,running,start:a,end:b,settings})
}
#[tauri::command] fn database_revision()->String{let path=db_path();let wal=PathBuf::from(format!("{}-wal",path.display()));[path,wal].iter().map(|p|std::fs::metadata(p).ok().map(|m|format!("{}:{}:{}",p.display(),m.len(),m.modified().ok().and_then(|t|t.duration_since(std::time::UNIX_EPOCH).ok()).map(|d|d.as_nanos()).unwrap_or_default())).unwrap_or_default()).collect::<Vec<_>>().join("|")}

#[tauri::command]
fn save_project(id:Option<i64>,name:String,color:String,rate:f64,path:String)->Result<i64,String>{
    let n=name.trim();
    if n.is_empty(){return Err("Project name is required".into())}
    let c=db()?;
    let old:String=c.query_row("SELECT path FROM projects WHERE id=?",[id],|r|r.get(0)).optional().map_err(|e|e.to_string())?.unwrap_or_default();
    let target=if let Some(id)=id {
        c.execute("UPDATE projects SET name=?,color=?,rate=?,path=? WHERE id=?",params![n,color,rate.max(0.0),path,id]).map_err(|e|e.to_string())?;
        id
    }else{
        c.execute("INSERT INTO projects(name,color,rate,path) VALUES(?,?,?,?)",params![n,color,rate.max(0.0),path]).map_err(|e|e.to_string())?;
        c.last_insert_rowid()
    };
    if !path.is_empty() && normalize_path(&path)!=normalize_path(&old){
        USAGE_SCAN_REQUESTED.store(true,Ordering::SeqCst);
    }
    Ok(target)
}
#[tauri::command] fn delete_project(id:i64)->Result<(),String>{db()?.execute("DELETE FROM projects WHERE id=?",[id]).map(|_|()).map_err(|e|e.to_string())}
#[tauri::command] fn save_folder(id:Option<i64>,project_id:i64,name:String,color:Option<String>,rate:Option<f64>,billable:bool)->Result<i64,String>{let n=name.trim();if n.is_empty(){return Err("Folder name is required".into())}let c=db()?;if let Some(id)=id{c.execute("UPDATE folders SET project_id=?,name=?,color=?,rate=?,billable=? WHERE id=?",params![project_id,n,color,rate,billable,id]).map_err(|e|e.to_string())?;Ok(id)}else{c.execute("INSERT INTO folders(project_id,name,color,rate,billable) VALUES(?,?,?,?,?)",params![project_id,n,color,rate,billable]).map_err(|e|e.to_string())?;Ok(c.last_insert_rowid())}}
#[tauri::command] fn delete_folder(id:i64)->Result<(),String>{db()?.execute("DELETE FROM folders WHERE id=?",[id]).map(|_|()).map_err(|e|e.to_string())}
#[tauri::command] fn save_task(id:Option<i64>,project_id:i64,folder_id:Option<i64>,name:String)->Result<i64,String>{let n=name.trim();if n.is_empty(){return Err("Task name is required".into())}let c=db()?;if let Some(id)=id{c.execute("UPDATE tasks SET project_id=?,folder_id=?,name=? WHERE id=?",params![project_id,folder_id,n,id]).map_err(|e|e.to_string())?;Ok(id)}else{c.execute("INSERT INTO tasks(project_id,folder_id,name) VALUES(?,?,?)",params![project_id,folder_id,n]).map_err(|e|e.to_string())?;Ok(c.last_insert_rowid())}}
#[tauri::command] fn delete_task(id:i64)->Result<(),String>{db()?.execute("DELETE FROM tasks WHERE id=?",[id]).map(|_|()).map_err(|e|e.to_string())}
#[tauri::command] fn start_timer(task_id:i64)->Result<(),String>{let mut c=db()?;let tx=c.transaction().map_err(|e|e.to_string())?;let n=now();tx.execute("UPDATE entries SET end=MAX(start,?) WHERE end IS NULL",[&n]).map_err(|e|e.to_string())?;tx.execute("INSERT INTO entries(task_id,start,end,source,last_activity) VALUES(?,?,NULL,'manual',NULL)",params![task_id,n]).map_err(|e|e.to_string())?;tx.commit().map_err(|e|e.to_string())}
#[tauri::command] fn stop_timer()->Result<(),String>{db()?.execute("UPDATE entries SET end=MAX(start,?) WHERE end IS NULL",[now()]).map(|_|()).map_err(|e|e.to_string())}
#[tauri::command] fn add_entry(task_id:i64,start:String,end:String)->Result<i64,String>{let(s,e)=clamp_entry(start,Some(end))?;let c=db()?;c.execute("INSERT INTO entries(task_id,start,end,source) VALUES(?,?,?,'manual')",params![task_id,s,e]).map_err(|e|e.to_string())?;Ok(c.last_insert_rowid())}
#[tauri::command] fn update_entry(id:i64,task_id:i64,start:String,end:Option<String>)->Result<(),String>{let(s,e)=clamp_entry(start,end)?;db()?.execute("UPDATE entries SET task_id=?,start=?,end=? WHERE id=?",params![task_id,s,e,id]).map(|_|()).map_err(|e|e.to_string())}
#[tauri::command] fn delete_entry(id:i64)->Result<(),String>{db()?.execute("DELETE FROM entries WHERE id=?",[id]).map(|_|()).map_err(|e|e.to_string())}
#[tauri::command] fn save_setting(key:String,value:String)->Result<(),String>{let allowed=["theme","currency","language","idle_minutes","zoom","contrast","reduce_transparency","opencode_timer"];let qa_allowed=cfg!(debug_assertions)&&key=="qa_dense_scroll_proof";if !allowed.contains(&key.as_str())&&!qa_allowed{return Err("Unknown setting".into())}db()?.execute("INSERT INTO settings(key,value) VALUES(?,?) ON CONFLICT(key) DO UPDATE SET value=excluded.value",params![key,value]).map(|_|()).map_err(|e|e.to_string())}
#[tauri::command] fn export_csv(start:String,end:String)->Result<String,String>{let c=db()?;let entries=all_entries(&c,&start,&end)?;let currency=setting(&c,"currency","USD");let sep=if ["BRL","EUR","ARS","DE","FR"].contains(&currency.as_str()){";"}else{","};let mut out=vec![format!("Date{sep}Start time{sep}End time{sep}Project{sep}Folder{sep}Task{sep}Hours{sep}Amount ({currency})")];for e in entries{let vals=[e.start[..10].to_string(),e.start[11..].to_string(),e.end.as_deref().unwrap_or("").get(11..).unwrap_or("").to_string(),e.project,e.folder.unwrap_or_default(),e.task,format!("{:.2}",e.seconds as f64/3600.0),format!("{:.2}",e.amount)];out.push(vals.iter().map(|v|csv_field(v,sep)).collect::<Vec<_>>().join(sep));}Ok(out.join("\r\n")+"\r\n")}
fn csv_field(v:&str,sep:&str)->String{let v=if v.chars().next().map(|x|"=+-@\t\r".contains(x)).unwrap_or(false){format!("'{v}")}else{v.to_owned()};if v.contains(sep)||v.contains('"')||v.contains('\n')||v.contains('\r'){format!("\"{}\"",v.replace('"',"\"\""))}else{v}}
#[tauri::command] async fn report(start:String,end:String)->Result<Snapshot,String>{snapshot(Some(start),Some(end)).await}
#[tauri::command] fn import_timemator(path:String)->Result<usize,String>{import_timemator_db(&path)}
#[tauri::command] async fn agent_status()->Vec<&'static str>{integrations::status()}
#[tauri::command] async fn agent_setup(agent:String)->Result<String,String>{integrations::setup(&agent)}
fn import_timemator_db(path:&str)->Result<usize,String>{let src=Path::new(path);if !src.exists(){return Err(format!("Timemator database not found: {path}"))}let tmp=data_root().join("import-tmp");fs::create_dir_all(&tmp).map_err(|e|e.to_string())?;let dst=tmp.join("timemator.sqlite");for ext in ["","-wal","-shm"]{let from=PathBuf::from(format!("{path}{ext}"));let to=PathBuf::from(format!("{}{ext}",dst.display()));if from.exists(){fs::copy(from,to).map_err(|e|e.to_string())?;}}let source=Connection::open(&dst).map_err(|e|e.to_string())?;let mut stmt=source.prepare("WITH RECURSIVE up(task,node,parent) AS (SELECT Z_PK,Z_PK,ZPARENT FROM ZNODE UNION ALL SELECT up.task,n.Z_PK,n.ZPARENT FROM up JOIN ZNODE n ON n.Z_PK=up.parent) SELECT coalesce(root.ZNAME,''),coalesce(t.ZNAME,''),CASE WHEN t.ZPARENT<>root.Z_PK THEN parent.ZNAME END,s.ZBEGIN+978307200,s.ZEND+978307200,CASE WHEN root.ZHOURLYRATEISSET=1 THEN root.ZHOURLYRATE END FROM ZSESSION s JOIN ZNODE t ON t.Z_PK=s.ZTASK JOIN up ON up.task=t.Z_PK AND up.parent IS NULL JOIN ZNODE root ON root.Z_PK=up.node LEFT JOIN ZNODE parent ON parent.Z_PK=t.ZPARENT WHERE s.ZEND IS NOT NULL ORDER BY s.ZBEGIN").map_err(|e|format!("Unsupported Timemator database: {e}"))?;let rows=stmt.query_map([],|r|Ok((r.get::<_,String>(0)?,r.get::<_,String>(1)?,r.get::<_,Option<String>>(2)?,r.get::<_,f64>(3)?,r.get::<_,f64>(4)?,r.get::<_,Option<f64>>(5)?))).map_err(|e|e.to_string())?.collect::<Result<Vec<_>,_>>().map_err(|e|e.to_string())?;let mut c=db()?;let tx=c.transaction().map_err(|e|e.to_string())?;let mut added=0;for(project,task,folder,start,end,rate)in rows{let pid=insert_project(&tx,&project,rate.unwrap_or(0.0))?;let fid=if let Some(name)=folder{Some(insert_folder(&tx,pid,&name)?)}else{None};let tid=insert_task(&tx,pid,fid,&task)?;let a=Local.timestamp_opt(start as i64,0).single().map(|d|d.naive_local().format("%Y-%m-%d %H:%M:%S").to_string()).unwrap_or_default();let b=Local.timestamp_opt(end as i64,0).single().map(|d|d.naive_local().format("%Y-%m-%d %H:%M:%S").to_string()).unwrap_or_default();let exists:bool=tx.query_row("SELECT EXISTS(SELECT 1 FROM entries WHERE task_id=? AND abs((julianday(start)-julianday(?))*86400)<1)",params![tid,a],|r|r.get(0)).unwrap_or(false);if !exists&&b>a{tx.execute("INSERT INTO entries(task_id,start,end) VALUES(?,?,?)",params![tid,a,b]).map_err(|e|e.to_string())?;added+=1;}}tx.commit().map_err(|e|e.to_string())?;let _=fs::remove_dir_all(tmp);Ok(added)}
fn insert_project(tx:&Transaction<'_>,name:&str,rate:f64)->Result<i64,String>{if let Some(id)=tx.query_row("SELECT id FROM projects WHERE name=? COLLATE NOCASE",[name],|r|r.get(0)).optional().map_err(|e|e.to_string())?{return Ok(id)}tx.execute("INSERT INTO projects(name,rate) VALUES(?,?)",params![name,rate]).map_err(|e|e.to_string())?;Ok(tx.last_insert_rowid())}
fn insert_folder(tx:&Transaction<'_>,pid:i64,name:&str)->Result<i64,String>{if let Some(id)=tx.query_row("SELECT id FROM folders WHERE project_id=? AND name=? COLLATE NOCASE",params![pid,name],|r|r.get(0)).optional().map_err(|e|e.to_string())?{return Ok(id)}tx.execute("INSERT INTO folders(project_id,name) VALUES(?,?)",params![pid,name]).map_err(|e|e.to_string())?;Ok(tx.last_insert_rowid())}
fn insert_task(tx:&Transaction<'_>,pid:i64,fid:Option<i64>,name:&str)->Result<i64,String>{if let Some(id)=tx.query_row("SELECT id FROM tasks WHERE project_id=? AND folder_id IS ? AND name=? COLLATE NOCASE",params![pid,fid,name],|r|r.get(0)).optional().map_err(|e|e.to_string())?{return Ok(id)}tx.execute("INSERT INTO tasks(project_id,folder_id,name) VALUES(?,?,?)",params![pid,fid,name]).map_err(|e|e.to_string())?;Ok(tx.last_insert_rowid())}

fn normalize_path(p:&str)->String{p.trim_end_matches(['\\','/']).replace('/',"\\").to_lowercase()}
fn project_for_path(c:&Connection,path:&str)->Result<Option<(i64,String)>,String>{let cwd=normalize_path(path);let mut q=c.prepare("SELECT id,name,path FROM projects WHERE path<>''").map_err(|e|e.to_string())?;let rows=q.query_map([],|r|Ok((r.get::<_,i64>(0)?,r.get::<_,String>(1)?,r.get::<_,String>(2)?))).map_err(|e|e.to_string())?.collect::<Result<Vec<_>,_>>().map_err(|e|e.to_string())?;Ok(rows.into_iter().filter(|(_,_,p)|{let root=normalize_path(p);cwd==root||cwd.starts_with(&(root+"\\"))}).max_by_key(|(_,_,p)|normalize_path(p).len()).map(|(i,n,_)|(i,n)))}
#[tauri::command] fn heartbeat(cwd:&str)->Result<(),String>{let c=db()?;let(pid,_)=project_for_path(&c,cwd)?.ok_or_else(||format!("No TimeCounter project is linked to {cwd}"))?;let current=c.query_row("SELECT e.id,t.project_id,e.source FROM entries e JOIN tasks t ON t.id=e.task_id WHERE e.end IS NULL",[],|r|Ok((r.get::<_,i64>(0)?,r.get::<_,i64>(1)?,r.get::<_,String>(2)?))).optional().map_err(|e|e.to_string())?;let stamp=now();if let Some((entry,project,source))=current{if source=="manual"&&project!=pid{return Ok(())}if project==pid&&source=="claude"{c.execute("UPDATE entries SET last_activity=? WHERE id=?",params![stamp,entry]).map_err(|e|e.to_string())?;return Ok(())}c.execute("UPDATE entries SET end=MAX(start,?) WHERE end IS NULL",[&stamp]).map_err(|e|e.to_string())?;}let tid=c.query_row("SELECT t.id FROM tasks t WHERE t.project_id=? ORDER BY (SELECT MAX(start) FROM entries e WHERE e.task_id=t.id) DESC LIMIT 1",[pid],|r|r.get::<_,i64>(0)).optional().map_err(|e|e.to_string())?.unwrap_or_else(||{c.execute("INSERT INTO tasks(project_id,name) VALUES(?,'General')",[pid]).ok();c.last_insert_rowid()});c.execute("INSERT INTO entries(task_id,start,source,last_activity) VALUES(?,?,'claude',?)",params![tid,stamp,stamp]).map_err(|e|e.to_string())?;Ok(())}
fn stamp_ms(ms:i64)->String{Local.timestamp_millis_opt(ms).single().unwrap_or_else(Local::now).format("%Y-%m-%d %H:%M:%S").to_string()}
fn ms_of(s:&str)->Option<i64>{dt(s).and_then(|n|Local.from_local_datetime(&n).single()).map(|d|d.timestamp_millis())}
fn close_own_entry(c:&Connection,id:i64,start:&str,last:&str,now_ms:i64,idle_ms:i64)->Result<bool,String>{
 let Some(last_ms)=ms_of(last) else{return Ok(false)};
 if now_ms.saturating_sub(last_ms)<=idle_ms{return Ok(false)}
 if last<=start{c.execute("DELETE FROM entries WHERE id=? AND end IS NULL",[id]).map_err(|e|e.to_string())?;}
 else{c.execute("UPDATE entries SET end=? WHERE id=? AND end IS NULL",params![last,id]).map_err(|e|e.to_string())?;}
 Ok(true)
}
fn end_own_entry(c:&Connection,id:i64,start:&str,last:&str)->Result<(),String>{
 if last<=start{c.execute("DELETE FROM entries WHERE id=? AND end IS NULL",[id]).map_err(|e|e.to_string())?;}
 else{c.execute("UPDATE entries SET end=? WHERE id=? AND end IS NULL",params![last,id]).map_err(|e|e.to_string())?;}
 Ok(())
}
#[derive(Clone,Copy,PartialEq,Debug)] struct OpenCodeState{cursor:i64,entry:Option<i64>}
fn opencode_state(c:&Connection)->OpenCodeState{
 let stored=c.query_row("SELECT value FROM settings WHERE key='opencode_activity_cursor'",[],|r|r.get::<_,String>(0)).optional().ok().flatten().and_then(|v|v.parse::<i64>().ok());
 let cursor=stored.unwrap_or_else(||{
  c.query_row("SELECT MAX(end) FROM entries WHERE source='opencode' AND end IS NOT NULL",[],|r|r.get::<_,Option<String>>(0)).optional().ok().flatten().flatten().and_then(|s|ms_of(&s)).map(|ms|ms.saturating_add(1000)).unwrap_or(0)
 });
 OpenCodeState{cursor,entry:setting(c,"opencode_activity_entry","").parse::<i64>().ok()}
}
fn save_opencode_state(c:&Connection,s:OpenCodeState)->Result<(),String>{
 c.execute("INSERT INTO settings(key,value) VALUES('opencode_activity_cursor',?) ON CONFLICT(key) DO UPDATE SET value=excluded.value",[s.cursor.to_string()]).map_err(|e|e.to_string())?;
 if let Some(id)=s.entry{c.execute("INSERT INTO settings(key,value) VALUES('opencode_activity_entry',?) ON CONFLICT(key) DO UPDATE SET value=excluded.value",[id.to_string()]).map_err(|e|e.to_string())?;}
 else{c.execute("DELETE FROM settings WHERE key='opencode_activity_entry'",[]).map_err(|e|e.to_string())?;}
 Ok(())
}
fn reconcile_opencode_stop(c:&Connection,s:&mut OpenCodeState)->Result<(),String>{
 let Some(id)=s.entry else{return Ok(())};
 match c.query_row("SELECT end FROM entries WHERE id=?",[id],|r|r.get::<_,Option<String>>(0)).optional().map_err(|e|e.to_string())?{
  Some(Some(end))=>{if let Some(ms)=ms_of(&end){s.cursor=s.cursor.max(ms.saturating_add(1000))}s.entry=None;}
  Some(None)=>{}
  None=>{s.entry=None;}
 }
 Ok(())
}
fn opencode_apply(c:&Connection,activity:Option<(i64,i64,String)>,now_ms:i64,idle_ms:i64,mut s:OpenCodeState)->Result<OpenCodeState,String>{
 let running=c.query_row("SELECT e.id,e.source,t.project_id,e.start,coalesce(e.last_activity,e.start) FROM entries e JOIN tasks t ON t.id=e.task_id WHERE e.end IS NULL",[],|r|Ok((r.get::<_,i64>(0)?,r.get::<_,String>(1)?,r.get::<_,i64>(2)?,r.get::<_,String>(3)?,r.get::<_,String>(4)?))).optional().map_err(|e|e.to_string())?;
 let Some((pid,at,_))=activity else{
  if let Some((id,source,_,start,last))=running{if source=="opencode"&&close_own_entry(c,id,&start,&last,now_ms,idle_ms)?{s.cursor=s.cursor.max(ms_of(&last).unwrap_or(0));s.entry=None}}
  return Ok(s)
 };
 let fresh=now_ms.saturating_sub(at)<=120_000;
 let newer=at>s.cursor;
 if let Some((id,source,owner,start,last))=running{
  if source!="opencode"{if newer{s.cursor=at};return Ok(s)}
  if owner==pid{
   let mut last_seen=last;
   if newer{if at>ms_of(&last_seen).unwrap_or(0){c.execute("UPDATE entries SET last_activity=? WHERE id=? AND end IS NULL",params![stamp_ms(at),id]).map_err(|e|e.to_string())?;last_seen=stamp_ms(at);}s.cursor=at;s.entry=Some(id);}
   if close_own_entry(c,id,&start,&last_seen,now_ms,idle_ms)?{s.cursor=s.cursor.max(ms_of(&last_seen).unwrap_or(0));s.entry=None;}
   return Ok(s)
  }
  if !fresh||!newer{if close_own_entry(c,id,&start,&last,now_ms,idle_ms)?{s.cursor=s.cursor.max(ms_of(&last).unwrap_or(0));s.entry=None}return Ok(s)}
  end_own_entry(c,id,&start,&last)?;s.entry=None
 }else if !fresh||!newer{return Ok(s)}
 let tid=c.query_row("SELECT t.id FROM tasks t WHERE t.project_id=? ORDER BY (SELECT MAX(start) FROM entries e WHERE e.task_id=t.id) DESC LIMIT 1",[pid],|r|r.get::<_,i64>(0)).optional().map_err(|e|e.to_string())?.unwrap_or_else(||{c.execute("INSERT INTO tasks(project_id,name) VALUES(?,'General')",[pid]).ok();c.last_insert_rowid()});
 let stamp=stamp_ms(at);
 c.execute("INSERT INTO entries(task_id,start,source,last_activity) VALUES(?,?,'opencode',?)",params![tid,stamp,stamp]).map_err(|e|e.to_string())?;
 s.cursor=at;s.entry=Some(c.last_insert_rowid());
 Ok(s)
}
fn opencode_auto_tick(c:&Connection)->Result<(),String>{
 if setting(c,"opencode_timer","0")!="1"{return Ok(())}
 let before=opencode_state(c);
 let mut state=before;
 reconcile_opencode_stop(c,&mut state)?;
 let paths=project_paths(c)?;
 if !paths.is_empty(){
  let now=Local::now().timestamp_millis();
  let activity=opencode::activity(&paths,now-86_400_000).map_err(|e|e.to_string())?;
  let idle=setting(c,"idle_minutes","10").parse::<i64>().unwrap_or(10).clamp(1,240)*60_000;
  state=opencode_apply(c,activity,now,idle,state)?;
 }
 if state!=before{save_opencode_state(c,state)?}
 Ok(())
}
fn opencode_worker(){std::thread::spawn(||loop{std::thread::sleep(StdDuration::from_secs(15));if let Ok(c)=db(){let _=opencode_auto_tick(&c);}});}
fn idle_worker(){std::thread::spawn(||loop{std::thread::sleep(StdDuration::from_secs(15));let Ok(c)=db()else{continue};let limit=setting(&c,"idle_minutes","10").parse::<i64>().unwrap_or(10).clamp(1,240);let r=c.query_row("SELECT id,start,last_activity FROM entries WHERE end IS NULL AND source IN ('claude','codex','opencode')",[],|r|Ok((r.get::<_,i64>(0)?,r.get::<_,String>(1)?,r.get::<_,Option<String>>(2)?))).optional().ok().flatten();if let Some((id,start,last))=r{if let Some(last)=last{if let Some(when)=dt(&last){if Local::now().naive_local()-when>Duration::minutes(limit){if last<=start{let _=c.execute("DELETE FROM entries WHERE id=? AND end IS NULL AND last_activity=?",params![id,last]);}else{let _=c.execute("UPDATE entries SET end=? WHERE id=? AND end IS NULL AND last_activity=?",params![last,id,last]);}}}}}});}

fn file_signature(path:&Path,size:u64)->String{let Ok(mut f)=File::open(path)else{return String::new()};let mut buf=[0u8;256];let want=size.min(buf.len() as u64) as usize;let Ok(n)=f.read(&mut buf[..want])else{return String::new()};let mut h=DefaultHasher::new();buf[..n].hash(&mut h);format!("{:016x}",h.finish())}
fn project_paths(c:&Connection)->Result<Vec<(String,i64)>,String>{let mut q=c.prepare("SELECT id,path FROM projects WHERE path<>''").map_err(|e|e.to_string())?;let rows=q.query_map([],|r|Ok((r.get::<_,i64>(0)?,r.get::<_,String>(1)?))).map_err(|e|e.to_string())?;Ok(rows.filter_map(|r|r.ok()).map(|(id,p)|(normalize_path(&p),id)).collect())}
fn match_project(paths:&[(String,i64)],cwd:&str)->Option<i64>{let n=normalize_path(cwd);paths.iter().filter(|(root,_)|{n==*root||n.strip_prefix(root).is_some_and(|s|s.starts_with('\\'))}).max_by_key(|(root,_)|root.len()).map(|(_,id)|*id)}
fn usage_scan_pass(app:&tauri::AppHandle)->Result<(bool,usize),String>{if USAGE_SCAN_RUNNING.swap(true,Ordering::SeqCst){return Ok((false,0))}let result=usage_scan_pass_inner(app);USAGE_SCAN_RUNNING.store(false,Ordering::SeqCst);result}
fn usage_scan_pass_inner(app:&tauri::AppHandle)->Result<(bool,usize),String>{
 let mut c=db()?;let paths=project_paths(&c)?;
 if paths.is_empty(){return Ok((false,0))}
 let roots=[("Claude Code",integrations::agent_dir("claude")?.join("projects")),("Codex",integrations::agent_dir("codex")?.join("sessions"))];
 let mut files=Vec::new();for(provider,root)in roots{if let Ok(walk)=walkdir(&root){for p in walk{files.push((provider,p));}}}

 let budget:u64=32*1024*1024;
 let per_file:u64=4*1024*1024;let mut spent=0u64;let (mut inserted,mut more)=opencode::scan(&mut c,&paths).unwrap_or((0,false));
 for(provider,path)in files{if spent>=budget{more=true;break}if let Ok((n,complete))=scan_usage_file(&mut c,provider,&path,&paths,&mut spent,per_file){inserted+=n;if !complete{more=true}}}
 if inserted>0{let _=app.emit("usage-updated",inserted);}
 Ok((more,inserted))
}
#[allow(clippy::too_many_arguments)]
fn scan_usage_file(c:&mut Connection,provider:&str,path:&Path,projects:&[(String,i64)],spent:&mut u64,per_file:u64)->Result<(usize,bool),String>{
 let key=path.to_string_lossy().to_string();let meta=fs::metadata(path).map_err(|e|e.to_string())?;let size=meta.len();let mtime=meta.modified().ok().and_then(|t|t.duration_since(std::time::UNIX_EPOCH).ok()).map(|d|d.as_secs()).unwrap_or(0);
 let(prev_offset,prev_state)=c.query_row("SELECT offset,state FROM usage_scan WHERE path=?",[&key],|r|Ok((r.get::<_,i64>(0)?,r.get::<_,String>(1)?))).optional().map_err(|e|e.to_string())?.unwrap_or((0,"{}".into()));
 let mut state:serde_json::Value=serde_json::from_str(&prev_state).unwrap_or_default();let mut offset=prev_offset.max(0) as u64;
 let prev_size=state["size"].as_u64();let prev_mtime=state["mtime"].as_u64();
 let unchanged=prev_size==Some(size)&&prev_mtime==Some(mtime)&&offset==size;
 if unchanged{return Ok((0,true))}
 let sig=file_signature(path,size);let prev_sig=state["sig"].as_str().unwrap_or("").to_string();
 if !prev_sig.is_empty()&&prev_sig!=sig{offset=0;state=serde_json::json!({});}
 if offset>size{offset=0;state=serde_json::json!({});}
 let mut next=state;
 if offset>=size{
  next["size"]=serde_json::json!(size);next["mtime"]=serde_json::json!(mtime);next["sig"]=serde_json::json!(sig);
  c.execute("INSERT INTO usage_scan(path,offset,state) VALUES(?,?,?) ON CONFLICT(path) DO UPDATE SET offset=excluded.offset,state=excluded.state",params![key,size as i64,serde_json::to_string(&next).unwrap_or_else(|_|"{}".into())]).map_err(|e|e.to_string())?;
  return Ok((0,true))
 }
 let limit=(size-offset).min(per_file);
 let mut file=File::open(path).map_err(|e|e.to_string())?;file.seek(SeekFrom::Start(offset)).map_err(|e|e.to_string())?;let mut data=Vec::with_capacity(limit as usize);file.take(limit).read_to_end(&mut data).map_err(|e|e.to_string())?;
 if data.is_empty(){return Ok((0,false))}
 let at_eof=offset+data.len() as u64>=size;let end=match data.iter().rposition(|b|*b==b'\n'){Some(i)=>i+1,None if at_eof && serde_json::from_slice::<serde_json::Value>(&data).is_err()=>return Ok((0,true)),None=>data.len()};
 if end==0{return Ok((0,true))}
 let mut pending:Vec<(String,i64,String,i64,i64,i64,String,String)>=Vec::new();
 for line in data[..end].split(|b|*b==b'\n').filter(|l|!l.is_empty()){
  let Ok(v)=serde_json::from_slice::<serde_json::Value>(line)else{continue};
  let day=||v["timestamp"].as_str().and_then(|d|chrono::DateTime::parse_from_rfc3339(d).ok()).map(|d|d.with_timezone(&Local).date_naive()).unwrap_or_else(||Local::now().date_naive()).to_string();
  if provider=="Claude Code"{
   if v["type"]!="assistant"{continue}
   let id=v["message"]["id"].as_str().unwrap_or("");if id.is_empty(){continue}
   let cwd=v["cwd"].as_str().unwrap_or("");let Some(pid)=match_project(projects,cwd)else{continue};
   let model=v["message"]["model"].as_str().unwrap_or("");let usage=&v["message"]["usage"];
   let input=usage["input_tokens"].as_i64().unwrap_or(0);let output=usage["output_tokens"].as_i64().unwrap_or(0);let cached=usage["cache_creation_input_tokens"].as_i64().unwrap_or(0)+usage["cache_read_input_tokens"].as_i64().unwrap_or(0);
   pending.push((id.to_string(),pid,model.to_string(),input,output,cached,cwd.to_string(),day()));
  }else{
   let payload=&v["payload"];if let Some(x)=payload["cwd"].as_str(){next["cwd"]=x.into()}if let Some(x)=payload["model"].as_str(){next["model"]=x.into()}
   if payload["type"]!="token_count"{continue}
   let cwd=next["cwd"].as_str().unwrap_or("").to_string();let Some(pid)=match_project(projects,&cwd)else{continue};
   let model=next["model"].as_str().unwrap_or("").to_string();let usage=&payload["info"]["total_token_usage"];
   if !usage.is_object(){continue}
   let total=[usage["input_tokens"].as_i64().unwrap_or(0),usage["output_tokens"].as_i64().unwrap_or(0),usage["cached_input_tokens"].as_i64().unwrap_or(0)];
   let before=next["totals"].as_array().map(|x|[x[0].as_i64().unwrap_or(0),x[1].as_i64().unwrap_or(0),x[2].as_i64().unwrap_or(0)]).unwrap_or([0,0,0]);
   let total=[total[0]-total[2],total[1],total[2]];next["totals"]=serde_json::json!(total);
   let delta=[total[0]-before[0],total[1]-before[1],total[2]-before[2]];
   if delta.iter().all(|x|*x>=0)&&delta.iter().any(|x|*x>0){pending.push((format!("codex:{key}:{total:?}"),pid,model,delta[0],delta[1],delta[2],cwd,day()));}
  }
 }
 let tx=c.transaction().map_err(|e|e.to_string())?;let mut added=0usize;
 for(id,pid,model,input,output,cached,cwd,day)in pending{
  if !id.is_empty(){let fresh=tx.execute("INSERT OR IGNORE INTO usage_seen(message_id,seen_at) VALUES(?,?)",params![id,now()]).map_err(|e|e.to_string())?;if fresh==0{continue}}
  tx.execute("INSERT INTO usage(project_id,provider,model,day,input,output,cached,folder) VALUES(?,?,?,?,?,?,?,?)",params![pid,provider,model,day,input,output,cached,cwd]).map_err(|e|e.to_string())?;added+=1;
 }
 next["size"]=serde_json::json!(size);next["mtime"]=serde_json::json!(mtime);next["sig"]=serde_json::json!(sig);
 tx.execute("INSERT INTO usage_scan(path,offset,state) VALUES(?,?,?) ON CONFLICT(path) DO UPDATE SET offset=excluded.offset,state=excluded.state",params![key,(offset+end as u64) as i64,serde_json::to_string(&next).unwrap_or_else(|_|"{}".into())]).map_err(|e|e.to_string())?;
 tx.commit().map_err(|e|e.to_string())?;*spent+=end as u64;Ok((added,offset+end as u64>=size))
}
fn walkdir(root:&Path)->Result<Vec<PathBuf>,String>{let mut files=Vec::new();let mut todo=vec![root.to_path_buf()];while let Some(dir)=todo.pop(){let Ok(entries)=fs::read_dir(dir)else{continue};for e in entries.flatten(){let p=e.path();if e.file_type().is_ok_and(|ft|ft.is_dir()){todo.push(p)}else if p.extension().is_some_and(|x|x=="jsonl"){files.push(p)}}}Ok(files)}

fn show_panel(app:&tauri::AppHandle){USAGE_SCAN_REQUESTED.store(true,Ordering::SeqCst);show_panel_route(app,None)}
fn window_background()->tauri::window::Color{let dark=db().ok().and_then(|c|c.query_row("SELECT value FROM settings WHERE key='theme'",[],|r|r.get::<_,String>(0)).ok()).map(|t|t=="dark").unwrap_or(false);if dark{tauri::window::Color(32,33,32,255)}else{tauri::window::Color(247,247,246,255)}}
fn show_panel_route(app:&tauri::AppHandle,page:Option<&str>){if let Some(w)=app.get_webview_window("main"){if page.is_none(){let _=w.show();let _=w.set_focus();return}let _=w.close();}let requested=if cfg!(debug_assertions){std::env::var("TIMECOUTER_CAPTURE_PAGE").ok()}else{None};let base=match requested.as_deref(){Some("Timeline")=>"index.html?page=Timeline",Some("Reports")=>"index.html?page=Reports",Some("Settings")=>"index.html?page=Settings",Some("popover")=>"index.html?popover=1",_=>if page==Some("Settings"){"index.html?page=Settings"}else{"index.html"}};let vertical=if cfg!(debug_assertions){std::env::var("TIMECOUTER_CAPTURE_VERTICAL_ZOOM").ok().filter(|v|["80","100","150"].contains(&v.as_str()))}else{None};let route=if requested.as_deref()==Some("Timeline"){format!("{base}{}",vertical.map(|v|format!("&verticalZoom={v}")).unwrap_or_default())}else if cfg!(debug_assertions)&&std::env::var_os("TIMECOUTER_CAPTURE_SCROLL_QA").is_some(){format!("{base}?qaScroll=1")}else{base.to_string()};let popover=requested.as_deref()==Some("popover");let (width,height,minw,minh)=if popover{(356.0,600.0,340.0,560.0)}else{(1180.0,720.0,1040.0,620.0)};let mut builder=WebviewWindowBuilder::new(app,"main",WebviewUrl::App(route.into())).title("TimeCounter").inner_size(width,height).min_inner_size(minw,minh).center();if popover{builder=builder.decorations(false)}else{builder=builder.decorations(false).background_color(window_background()).shadow(true)}#[cfg(debug_assertions)]if let Ok(port)=std::env::var("TIMECOUTER_CDP_PORT"){builder=builder.additional_browser_args(&format!("--remote-debugging-port={port}"));}#[cfg(debug_assertions)]if !popover&&std::env::var_os("TIMECOUTER_STARTUP_QA").is_some(){let epoch=std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d|d.as_millis()).unwrap_or(0);builder=builder.initialization_script(startup_probe_script(epoch));}if std::env::var_os("TIMECOUTER_AUTOTEST").is_some(){builder=builder.visible(false)}if let Ok(w)=builder.build(){if std::env::var_os("TIMECOUTER_AUTOTEST").is_none(){let _=w.show();let _=w.set_focus();}}}
fn show_popover(app:&tauri::AppHandle){if let Some(w)=app.get_webview_window("popover"){let _=w.show();let _=w.set_focus();return}let mut builder=WebviewWindowBuilder::new(app,"popover",WebviewUrl::App("index.html?popover=1".into())).title("TimeCounter").inner_size(356.0,600.0).min_inner_size(340.0,560.0).max_inner_size(400.0,680.0).center().decorations(false).resizable(false).always_on_top(true).skip_taskbar(true).transparent(true);if std::env::var_os("TIMECOUTER_AUTOTEST").is_some(){builder=builder.visible(false)}if let Ok(w)=builder.build(){if std::env::var_os("TIMECOUTER_AUTOTEST").is_none(){let _=w.show();let _=w.set_focus();}}}
#[cfg(all(windows,debug_assertions))]
fn capture_preview(window:tauri::WebviewWindow,path:PathBuf,edit_folder:bool){
 use webview2_com::{CapturePreviewCompletedHandler,ExecuteScriptCompletedHandler,PrintToPdfCompletedHandler,Microsoft::Web::WebView2::Win32::{COREWEBVIEW2_CAPTURE_PREVIEW_IMAGE_FORMAT_PNG,ICoreWebView2Controller,ICoreWebView2_7,ICoreWebView2PrintSettings}};
 use windows::{core::Interface,Win32::{Foundation::HGLOBAL,System::Com::{STATFLAG_NONAME,STATSTG,STREAM_SEEK_SET,StructuredStorage::CreateStreamOnHGlobal}}};
 let log=path.with_extension("log");let log_start=log.clone();let _=window.with_webview(move|webview|unsafe{
  let _=fs::write(&log_start,"with_webview callback entered\n");
  let controller:ICoreWebView2Controller=webview.controller();
  let Ok(core)=controller.CoreWebView2() else{let _=fs::write(&log_start,"CoreWebView2 failed\n");return};let _=fs::write(&log_start,"CoreWebView2 ready\n");
  let controller_for_capture=controller.clone();let pdf_path=std::env::var_os("TIMECOUTER_CAPTURE_PDF").map(PathBuf::from);let perf_out=path.with_extension("perf.json");
  let take=move||{
   let Ok(stream)=CreateStreamOnHGlobal(HGLOBAL::default(),true)else{let _=fs::write(&log_start,"CreateStream failed\n");return};let saved=stream.clone();let out=path.clone();let log_done=log_start.clone();
   let done=CapturePreviewCompletedHandler::create(Box::new(move|result|{let _=fs::write(&log_done,format!("CapturePreview callback {:?}\n",result.is_ok()));if result.is_ok(){let mut stat=STATSTG::default();if saved.Stat(&mut stat,STATFLAG_NONAME).is_ok(){let mut pos=0;let _=saved.Seek(0,STREAM_SEEK_SET,Some(&mut pos));let mut bytes=vec![0u8;stat.cbSize as usize];let mut read=0;let _=saved.Read(bytes.as_mut_ptr().cast(),bytes.len() as u32,Some(&mut read)).ok();let _=fs::write(&out,&bytes[..read as usize]);}}Ok(())}));
   if let Ok(view)=controller_for_capture.CoreWebView2(){let result=view.CapturePreview(COREWEBVIEW2_CAPTURE_PREVIEW_IMAGE_FORMAT_PNG,&stream,&done);let _=fs::write(&log_start,format!("CapturePreview invoked {:?}\n",result.is_ok()));if let Some(pdf)=pdf_path{if let Ok(view7)=view.cast::<ICoreWebView2_7>(){let dest=windows::core::HSTRING::from(pdf.to_string_lossy().as_ref());let pdf_done=PrintToPdfCompletedHandler::create(Box::new(move|hr,ok|{if hr.is_ok()&&ok{let _=fs::write(pdf.with_extension("pdf-ready"),b"ok");}Ok(())}));let _=view7.PrintToPdf(windows::core::PCWSTR(dest.as_ptr()),None::<&ICoreWebView2PrintSettings>,&pdf_done);}}}else{let _=fs::write(&log_start,"CoreWebView2 for capture failed\n");}
  };
  if edit_folder{let script=windows::core::HSTRING::from("(()=>{const s=document.querySelector('.tree-folder .row-menu > summary');if(s)s.click();const b=[...document.querySelectorAll('.tree-folder .row-menu button')].find(x=>x.textContent.includes('Edit'));if(b)b.click()})()");let cb=ExecuteScriptCompletedHandler::create(Box::new(move|_,_|{take();Ok(())}));let _=core.ExecuteScript(&script,&cb);}else{let script=windows::core::HSTRING::from("JSON.stringify((()=>{const n=performance.getEntriesByType('navigation')[0],g=document.querySelector('.timeline-grid'),s=g&&getComputedStyle(g).getPropertyValue('--hour').trim(),e=document.querySelector('.entries-column'),q=document.querySelector('.timeline-zoom select');return {url:location.href,readyState:document.readyState,contentNodes:document.querySelectorAll('.entry-row,.timeline-block,.daily-record').length,mountedEntryRows:document.querySelectorAll('.entry-row').length,entriesScrollHeight:e?.scrollHeight,chartDays:document.querySelectorAll('.chart-day').length,domInteractiveMs:n?.domInteractive,domContentLoadedMs:n?.domContentLoadedEventEnd,loadEventMs:n?.loadEventEnd,timelineVerticalZoom:q?.value,timelineHourPixels:s,timelineTrackPixels:document.querySelector('.timeline-track')?.getBoundingClientRect().height,timelineViewportPixels:document.querySelector('.timeline-scroll')?.getBoundingClientRect().height,denseScrollQa:window.__tcDenseScrollQa??null})())");let metrics=perf_out.clone();let cb=ExecuteScriptCompletedHandler::create(Box::new(move|hr,result|{let value=if hr.is_ok(){result.to_string()}else{format!("failure {hr:?}")};let _=fs::write(metrics,value);take();Ok(())}));let _=core.ExecuteScript(&script,&cb);}
 });
}
#[cfg(all(windows,debug_assertions))]
fn qa_keyboard_events(window:tauri::WebviewWindow){
 use webview2_com::ExecuteScriptCompletedHandler;
 let log=std::env::var_os("TIMECOUTER_CAPTURE_DIR").map(PathBuf::from).unwrap_or_else(std::env::temp_dir).join("keyboard-events.log");
 let _=window.with_webview(move|webview|unsafe{let controller=webview.controller();let Ok(core)=controller.CoreWebView2()else{return};let script=windows::core::HSTRING::from("(()=>{const k=(key,code,ctrlKey=false)=>window.dispatchEvent(new KeyboardEvent('keydown',{key,code,ctrlKey,bubbles:true,cancelable:true}));k('0','Digit0',true);setTimeout(()=>{document.querySelector('.task-label')?.click();k(' ','Space');setTimeout(()=>{k(' ','Space');setTimeout(()=>k(' ','Space'),1400)},600)},300);return 'Ctrl+0, selection, Space pause/resume/pause dispatched'})()");let output=log.clone();let cb=ExecuteScriptCompletedHandler::create(Box::new(move|hr,result|{let text=if hr.is_ok(){result.to_string()}else{format!("failure {hr:?}")};let _=fs::write(output,text);Ok(())}));let _=core.ExecuteScript(&script,&cb);});
}
#[tauri::command] fn open_main_panel(app:tauri::AppHandle,window:tauri::WebviewWindow,page:Option<String>){let _=window.close();show_panel_route(&app,page.as_deref())}
#[tauri::command] fn close_popover(window:tauri::WebviewWindow){let _=window.close();}
fn tray_image()->tauri::image::Image<'static>{let mut rgba=vec![0u8;32*32*4];for y in 0..32{for x in 0..32{let dx=x as i32-16;let dy=y as i32-16;let disk=dx*dx+dy*dy<220;let hand=(y==16&&x>15&&x<26)||(x==16&&y>7&&y<17);if disk||hand{let i=(y*32+x)*4;let c=if hand{[255,255,255,255]}else{[77,131,197,255]};rgba[i..i+4].copy_from_slice(&c);}}}tauri::image::Image::new_owned(rgba,32,32)}
#[cfg(windows)]#[link(name="kernel32")]unsafe extern "system"{fn CreateMutexW(attrs:*mut core::ffi::c_void,initial:i32,name:*const u16)->*mut core::ffi::c_void;fn GetLastError()->u32;fn CloseHandle(handle:*mut core::ffi::c_void)->i32;fn CreateEventW(attrs:*mut core::ffi::c_void,manual:i32,initial:i32,name:*const u16)->*mut core::ffi::c_void;fn OpenEventW(access:u32,inherit:i32,name:*const u16)->*mut core::ffi::c_void;fn SetEvent(handle:*mut core::ffi::c_void)->i32;fn WaitForSingleObject(handle:*mut core::ffi::c_void,millis:u32)->u32;}
#[cfg(windows)]fn instance_id()->u64{let root=data_root().to_string_lossy().to_lowercase();let mut h=1469598103934665603u64;for b in root.bytes(){h^=b as u64;h=h.wrapping_mul(1099511628211);}h}
#[cfg(windows)]fn instance_name(prefix:&str)->Vec<u16>{format!("Local\\{prefix}-{:016x}",instance_id()).encode_utf16().chain([0]).collect()}
#[cfg(windows)]fn signal_open(){unsafe{let n=instance_name("TimeCounterOpen");let e=OpenEventW(2,0,n.as_ptr());if !e.is_null(){SetEvent(e);CloseHandle(e);}}}
#[cfg(debug_assertions)]
#[tauri::command] fn qa_startup_report(payload:String)->Result<(),String>{let path=std::env::var("TIMECOUTER_STARTUP_QA").map_err(|_|"TIMECOUTER_STARTUP_QA is not set".to_string())?;fs::write(path,payload).map_err(|e|e.to_string())}
#[cfg(debug_assertions)]
fn startup_probe_script(start_epoch:u128)->String{format!(r#"(()=>{{
const started={start_epoch};
const sleep=ms=>new Promise(r=>setTimeout(r,ms));
const waitFor=async(fn,ms)=>{{const end=performance.now()+ms;while(performance.now()<end){{if(fn())return true;await sleep(40)}}return false}};
(async()=>{{
 try{{
  const ready=await waitFor(()=>document.querySelector('.win-titlebar')&&document.querySelector('.period-heading h1')&&document.querySelector('.period-heading h1').textContent.trim(),60000);
  const readyAt=Date.now();
  let action={{ok:false}};
  const first=document.querySelector('.task-row .play');
  if(first){{
   const t=performance.now();first.click();
   const startOk=await waitFor(()=>!!document.querySelector('.task-row.current'),8000);
   const startMs=performance.now()-t;
   const stop=document.querySelector('.task-row.current .play');if(stop)stop.click();
   const stopOk=await waitFor(()=>!document.querySelector('.task-row.current'),8000);
   action={{ok:startOk&&stopOk,startMs:startMs,stopMs:performance.now()-t-startMs,totalMs:performance.now()-t}};
  }}
  let titlebar={{maximize:false,restore:false}};
  try{{const maxButton=document.querySelectorAll('.win-btn')[1];if(maxButton){{maxButton.click();await sleep(500);const maxed=await window.__TAURI_INTERNALS__.invoke('plugin:window|is_maximized');maxButton.click();await sleep(500);const restored=await window.__TAURI_INTERNALS__.invoke('plugin:window|is_maximized');titlebar={{maximize:!!maxed,restore:!restored}};}}}}catch(e){{titlebar={{error:String(e)}}}}
  const t2=performance.now();
  let snapshot={{ok:false}};
  try{{const s=await window.__TAURI_INTERNALS__.invoke('snapshot',{{}});snapshot={{ok:true,ms:performance.now()-t2,projects:s.projects.length,entries:s.entries.length,tasks:s.tasks.length,usage:s.usage.length}};}}catch(e){{snapshot={{ok:false,error:String(e)}}}}
  const nav=performance.getEntriesByType('navigation')[0];
  const payload=JSON.stringify({{ok:ready,startEpoch:started,readyAt:readyAt,readyMs:readyAt-started,action:action,titlebar:titlebar,snapshot:snapshot,domInteractive:nav?nav.domInteractive:null,domContentLoaded:nav?nav.domContentLoadedEventEnd:null,loadEvent:nav?nav.loadEventEnd:null}});
  await window.__TAURI_INTERNALS__.invoke('qa_startup_report',{{payload:payload}});
 }}catch(e){{
  try{{await window.__TAURI_INTERNALS__.invoke('qa_startup_report',{{payload:JSON.stringify({{ok:false,error:String(e),startEpoch:started}})}})}}catch(_){{}}
 }}
}})();
}})();"#)}
fn start_usage_worker(app:tauri::AppHandle){std::thread::spawn(move||{std::thread::sleep(StdDuration::from_millis(1200));loop{USAGE_SCAN_REQUESTED.store(false,Ordering::SeqCst);let mut more=false;if let Ok((budget_more,_))=usage_scan_pass(&app){more=budget_more}if more{std::thread::sleep(StdDuration::from_millis(750));continue}let mut waited=0u64;while waited<120{std::thread::sleep(StdDuration::from_secs(1));waited+=1;if USAGE_SCAN_REQUESTED.swap(false,Ordering::SeqCst){break}}}});}
fn main(){
 #[cfg(windows)]let mutex=unsafe{let name=instance_name("TimeCounterMain");let h=CreateMutexW(std::ptr::null_mut(),0,name.as_ptr());if h.is_null(){return}if GetLastError()==183{CloseHandle(h);signal_open();return}h};
 #[cfg(windows)]let open_event=unsafe{let n=instance_name("TimeCounterOpen");CreateEventW(std::ptr::null_mut(),0,0,n.as_ptr())};
 #[cfg(windows)]let event_raw=open_event as usize;
 let builder=tauri::Builder::default().plugin(tauri_plugin_dialog::init()).plugin(tauri_plugin_fs::init()).setup(move|app|{
  let open=MenuItem::with_id(app,"open","Open TimeCounter",true,None::<&str>)?;let quit=MenuItem::with_id(app,"quit","Quit",true,None::<&str>)?;let menu=Menu::with_items(app,&[&open,&quit])?;
  let tray=TrayIconBuilder::new().icon(tray_image()).menu(&menu).tooltip("TimeCounter").on_menu_event(|app,e|match e.id().as_ref(){"open"=>show_panel(app),"quit"=>{EXIT_FROM_TRAY.store(true,Ordering::SeqCst);app.exit(0)},_=>{}}).on_tray_icon_event(|tray,e|if let TrayIconEvent::Click{button:MouseButton::Left,button_state:MouseButtonState::Up,..}=e{show_popover(tray.app_handle())}).build(app)?;
  app.manage(tray);show_panel(app.handle());
  #[cfg(all(windows,debug_assertions))]if let Some(dir)=std::env::var_os("TIMECOUTER_CAPTURE_DIR").map(PathBuf::from){let page=std::env::var("TIMECOUTER_CAPTURE_PAGE").unwrap_or_default();if let Some(w)=app.get_webview_window("main"){if std::env::var_os("TIMECOUTER_CAPTURE_KEYS").is_some(){qa_keyboard_events(w.clone());}let path=dir.join(if page=="popover"{"popover.png"}else if page=="Timeline"{"timeline.png"}else if page=="Reports"{"reports.png"}else if page=="folder-editor"{"folder-editor.png"}else{"tracking.png"});let edit=page=="folder-editor";std::thread::spawn(move||{let delay=if std::env::var_os("TIMECOUTER_CAPTURE_SCROLL_QA").is_some(){20}else{5};std::thread::sleep(StdDuration::from_secs(delay));capture_preview(w,path,edit);});}}
  idle_worker();opencode_worker();start_usage_worker(app.handle().clone());
  #[cfg(windows)]{let handle=app.handle().clone();std::thread::spawn(move||loop{let result=unsafe{WaitForSingleObject(event_raw as *mut core::ffi::c_void,500)};if result==0{let h=handle.clone();let _=handle.run_on_main_thread(move||show_panel(&h));}});}
  if let Some(ms)=std::env::var("TIMECOUTER_AUTOTEST_EXIT_MS").ok().and_then(|s|s.parse::<u64>().ok()){let handle=app.handle().clone();std::thread::spawn(move||{std::thread::sleep(StdDuration::from_millis(ms));EXIT_FROM_TRAY.store(true,Ordering::SeqCst);handle.exit(0);});}Ok(())
 });
 #[cfg(debug_assertions)]
 let builder=builder.invoke_handler(tauri::generate_handler![snapshot,database_revision,save_project,delete_project,save_folder,delete_folder,save_task,delete_task,start_timer,stop_timer,add_entry,update_entry,delete_entry,save_setting,export_csv,report,import_timemator,agent_status,agent_setup,heartbeat,open_main_panel,close_popover,qa_startup_report]);
 #[cfg(not(debug_assertions))]
 let builder=builder.invoke_handler(tauri::generate_handler![snapshot,database_revision,save_project,delete_project,save_folder,delete_folder,save_task,delete_task,start_timer,stop_timer,add_entry,update_entry,delete_entry,save_setting,export_csv,report,import_timemator,agent_status,agent_setup,heartbeat,open_main_panel,close_popover]);
 let application=builder.build(tauri::generate_context!()).expect("TimeCounter failed");
 application.run(|_,event|if let RunEvent::ExitRequested{api,..}=event{if !EXIT_FROM_TRAY.load(Ordering::SeqCst){api.prevent_exit();}});
 #[cfg(windows)]unsafe{CloseHandle(open_event);CloseHandle(mutex);}
}
#[cfg(test)]
mod tests{
 use super::*;
 fn fixture()->Connection{
  let c=Connection::open_in_memory().unwrap();
  c.execute_batch("CREATE TABLE projects(id INTEGER PRIMARY KEY,name TEXT,color TEXT,rate REAL,path TEXT);
   CREATE TABLE tasks(id INTEGER PRIMARY KEY,project_id INTEGER,folder_id INTEGER,name TEXT);
   CREATE TABLE entries(id INTEGER PRIMARY KEY,task_id INTEGER,start TEXT,end TEXT,source TEXT,last_activity TEXT);
   CREATE TABLE settings(key TEXT PRIMARY KEY,value TEXT NOT NULL);
   INSERT INTO projects VALUES(10,'Studio','blue',0,'C:/Studio');
   INSERT INTO tasks VALUES(20,10,NULL,'General');").unwrap();
  c
 }
 #[test]
 fn opencode_stop_requires_new_message_after_restart(){
  let c=fixture();
  let t=Local::now().timestamp_millis();
  let msg=Some((10,t-1000,"C:/Studio".to_string()));
  let state=opencode_apply(&c,msg.clone(),t,60_000,OpenCodeState{cursor:0,entry:None}).unwrap();
  c.execute("UPDATE entries SET end=? WHERE id=?",params![stamp_ms(t+2000),state.entry.unwrap()]).unwrap();
  save_opencode_state(&c,state).unwrap();
  let mut restarted=opencode_state(&c);
  reconcile_opencode_stop(&c,&mut restarted).unwrap();
  restarted=opencode_apply(&c,msg,t+30_000,60_000,restarted).unwrap();
  assert_eq!(c.query_row("SELECT count(*) FROM entries WHERE source='opencode' AND end IS NULL",[],|r|r.get::<_,i64>(0)).unwrap(),0);
  let new_msg=Some((10,t+4000,"C:/Studio".to_string()));
  opencode_apply(&c,new_msg,t+40_000,60_000,restarted).unwrap();
  assert_eq!(c.query_row("SELECT count(*) FROM entries WHERE source='opencode' AND end IS NULL",[],|r|r.get::<_,i64>(0)).unwrap(),1);
 }
 #[test]
 fn opencode_auto_starts_and_idles_without_touching_manual(){
  let c=fixture();
  let now=Local::now().timestamp_millis();
  let activity=Some((10,now-1000,"C:/Studio".to_string()));
  let mut state=OpenCodeState{cursor:0,entry:None};
  state=opencode_apply(&c,activity.clone(),now,60_000,state).unwrap();
  let(source,last):(String,String)=c.query_row("SELECT source,last_activity FROM entries WHERE end IS NULL",[],|r|Ok((r.get(0)?,r.get(1)?))).unwrap();
  assert_eq!(source,"opencode");
  assert_eq!(state.cursor,now-1000);
  assert_eq!(last,stamp_ms(now-1000));
  save_opencode_state(&c,state).unwrap();
  let mut restored=opencode_state(&c);
  assert_eq!(restored,state);
  let stop=now+2000;
  c.execute("UPDATE entries SET end=? WHERE id=?",params![stamp_ms(stop),state.entry.unwrap()]).unwrap();
  reconcile_opencode_stop(&c,&mut restored).unwrap();
  assert_eq!(restored.entry,None);
  assert!(restored.cursor>=stop);
  restored=opencode_apply(&c,activity,now+30_000,60_000,restored).unwrap();
  assert_eq!(c.query_row("SELECT count(*) FROM entries WHERE source='opencode' AND end IS NULL",[],|r|r.get::<_,i64>(0)).unwrap(),0);
  let newer=Some((10,now+4000,"C:/Studio".to_string()));
  restored=opencode_apply(&c,newer,now+40_000,60_000,restored).unwrap();
  assert_eq!(c.query_row("SELECT count(*) FROM entries WHERE source='opencode' AND end IS NULL",[],|r|r.get::<_,i64>(0)).unwrap(),1);
  c.execute("UPDATE entries SET end=? WHERE source='opencode' AND end IS NULL",[stamp_ms(now+41_000)]).unwrap();
  reconcile_opencode_stop(&c,&mut restored).unwrap();
  c.execute("INSERT INTO entries(task_id,start,end,source,last_activity) VALUES(20,'2026-01-01 10:00:00',NULL,'manual','2026-01-01 10:00:00')",[]).unwrap();
  let consumed=Some((10,now+50_000,"C:/Studio".to_string()));
  restored=opencode_apply(&c,consumed.clone(),now+60_000,60_000,restored).unwrap();
  assert_eq!(restored.cursor,now+50_000,"other timers still consume activity");
  assert_eq!(c.query_row("SELECT count(*) FROM entries WHERE source='opencode' AND end IS NULL",[],|r|r.get::<_,i64>(0)).unwrap(),0);
  c.execute("UPDATE entries SET end=? WHERE source='manual' AND end IS NULL",[stamp_ms(now+61_000)]).unwrap();
  restored=opencode_apply(&c,consumed,now+70_000,60_000,restored).unwrap();
  assert_eq!(c.query_row("SELECT count(*) FROM entries WHERE source='opencode' AND end IS NULL",[],|r|r.get::<_,i64>(0)).unwrap(),0);
  let after_stop=Some((10,now+51_000,"C:/Studio".to_string()));
  let mut after=opencode_apply(&c,after_stop,now+80_000,60_000,restored).unwrap();
  assert_eq!(c.query_row("SELECT count(*) FROM entries WHERE source='opencode' AND end IS NULL",[],|r|r.get::<_,i64>(0)).unwrap(),1);
  let idle_activity=Some((10,now+90_000,"C:/Studio".to_string()));
  after=opencode_apply(&c,idle_activity.clone(),now+91_000,60_000,after).unwrap();
  assert_eq!(c.query_row("SELECT count(*) FROM entries WHERE source='opencode' AND end IS NULL",[],|r|r.get::<_,i64>(0)).unwrap(),1);
  after=opencode_apply(&c,idle_activity,now+152_000,60_000,after).unwrap();
  assert_eq!(c.query_row("SELECT count(*) FROM entries WHERE source='opencode' AND end IS NULL",[],|r|r.get::<_,i64>(0)).unwrap(),0);
  assert_eq!(after.entry,None);
 }
}

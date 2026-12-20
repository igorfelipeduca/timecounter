#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]
mod integrations;
#[cfg(test)]
mod history_tests;
mod opencode;
mod schema;
mod parallel;
use chrono::{Datelike, Duration, Local, NaiveDate, NaiveDateTime, TimeZone};
use rusqlite::{params, Connection, OptionalExtension, Transaction};
use serde::Serialize;
use std::{collections::{hash_map::DefaultHasher,HashMap}, fs::{self,File}, hash::{Hash,Hasher}, io::{Read,Seek,SeekFrom}, path::{Path, PathBuf}, sync::{Condvar,Mutex,atomic::{AtomicBool,AtomicU64,Ordering}}, time::Duration as StdDuration};
use tauri::{menu::{Menu, MenuItem}, tray::{MouseButton, MouseButtonState, TrayIconBuilder, TrayIconEvent}, Emitter, LogicalSize, Manager, PhysicalPosition, Position, Rect, RunEvent, Size, WebviewUrl, WebviewWindowBuilder};
static EXIT_FROM_TRAY:AtomicBool=AtomicBool::new(false);
static USAGE_SCAN_RUNNING:AtomicBool=AtomicBool::new(false);
static POPOVER_PINNED:AtomicBool=AtomicBool::new(false);
static POPOVER_HIDDEN_AT:AtomicU64=AtomicU64::new(0);
static POPOVER_EPOCH:AtomicU64=AtomicU64::new(0);
static POPOVER_RELEASE_AT:AtomicU64=AtomicU64::new(0);
static POPOVER_RELEASE_EPOCH:AtomicU64=AtomicU64::new(0);
static SCHEMA_READY:AtomicBool=AtomicBool::new(false);
static SCHEMA_INIT:Mutex<()>=Mutex::new(());
// Workers sleep on condition variables instead of waking on short fixed intervals.
static MAINTENANCE_SIGNAL:(Mutex<bool>,Condvar)=(Mutex::new(false),Condvar::new());
static USAGE_SIGNAL:(Mutex<bool>,Condvar)=(Mutex::new(false),Condvar::new());

fn data_root() -> PathBuf {
    std::env::var_os("APPDATA").map(PathBuf::from).unwrap_or_else(std::env::temp_dir).join("TimeCounter")
}
fn db_path() -> PathBuf { data_root().join("timecounter.sqlite3") }
fn db() -> Result<Connection, String> {
    fs::create_dir_all(data_root()).map_err(|e| e.to_string())?;
    let c = Connection::open(db_path()).map_err(|e| e.to_string())?;
    c.busy_timeout(StdDuration::from_secs(6)).map_err(|e| e.to_string())?;
    // Per-connection pragmas only. journal_mode is persistent and is set once
    // when the schema is created, so opening a command does not take a lock.
    c.execute_batch("PRAGMA foreign_keys=ON; PRAGMA synchronous=NORMAL;").map_err(|e| e.to_string())?;
    if !SCHEMA_READY.load(Ordering::Acquire) {
      let _guard=SCHEMA_INIT.lock().unwrap_or_else(|p|p.into_inner());
      if !SCHEMA_READY.load(Ordering::Acquire) {
        schema::ensure(&c)?;
        SCHEMA_READY.store(true,Ordering::Release);
      }
    }
    schema::persist_wal(&c);
    Ok(c)
}
fn now() -> String { Local::now().format("%Y-%m-%d %H:%M:%S").to_string() }
fn dt(s: &str) -> Option<NaiveDateTime> { NaiveDateTime::parse_from_str(s, "%Y-%m-%d %H:%M:%S").ok().or_else(|| NaiveDateTime::parse_from_str(s, "%Y-%m-%dT%H:%M:%S").ok()) }
// Persisted timestamps have fixed-width fields. Avoid running the generic
// format parser for every endpoint, but retain it for older imported formats.
fn stored_time(s: &str) -> Option<NaiveDateTime> {
    let b = s.as_bytes();
    if b.len() == 19 && b[4] == b'-' && b[7] == b'-'
        && matches!(b[10], b' ' | b'T') && b[13] == b':' && b[16] == b':'
    {
        let pair = |i: usize| {
            let a = b[i].wrapping_sub(b'0');
            let b = b[i + 1].wrapping_sub(b'0');
            (a < 10 && b < 10).then(|| u32::from(a * 10 + b))
        };
        let parse = || {
            let year = (pair(0)? * 100 + pair(2)?) as i32;
            NaiveDate::from_ymd_opt(year, pair(5)?, pair(8)?)?
                .and_hms_opt(pair(11)?, pair(14)?, pair(17)?)
        };
        if let Some(value) = parse() {
            return Some(value);
        }
    }
    dt(s)
}
fn seconds(start: &str, end: Option<&str>) -> i64 { stored_time(start).map(|a| (end.and_then(stored_time).unwrap_or_else(||Local::now().naive_local()) - a).num_seconds().max(0)).unwrap_or(0) }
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
#[derive(Serialize)] struct Snapshot { parallel:parallel::Parallel, projects:Vec<Project>,tasks:Vec<Task>,entries:Vec<Entry>,usage:Vec<Usage>,active:Vec<Entry>,running:Option<Entry>,start:String,end:String,settings:Settings,change_seq:i64 }
#[derive(Serialize)] struct ChangePatch { full:bool,change_seq:i64,entries:Vec<Entry>,deleted:Vec<i64>,active:Vec<Entry>,running:Option<Entry>,usage_changed:bool }
#[derive(Serialize,Clone)] struct Settings { theme:String,currency:String,language:String,idle_minutes:i64,zoom:f64,contrast:bool,reduce_transparency:bool,opencode_timer:bool }
fn setting(c:&Connection,key:&str,default:&str)->String { c.query_row("SELECT value FROM settings WHERE key=?",[key],|r|r.get(0)).unwrap_or(default.into()) }
fn read_settings(c:&Connection)->Settings { Settings { theme:setting(c,"theme","system"),currency:setting(c,"currency","USD"),language:setting(c,"language","en"),idle_minutes:setting(c,"idle_minutes","10").parse().unwrap_or(10).clamp(1,240),zoom:setting(c,"zoom","1").parse::<f64>().unwrap_or(1.0).clamp(0.8,1.5),contrast:setting(c,"contrast","0")=="1",reduce_transparency:setting(c,"reduce_transparency","0")=="1",opencode_timer:setting(c,"opencode_timer","0")=="1" } }
fn range_default() -> (String,String) { let n=Local::now().naive_local().date(); let a=NaiveDate::from_ymd_opt(n.year(),n.month(),1).unwrap();let b=if n.month()==12{NaiveDate::from_ymd_opt(n.year()+1,1,1).unwrap()}else{NaiveDate::from_ymd_opt(n.year(),n.month()+1,1).unwrap()};(format!("{a} 00:00:00"),format!("{b} 00:00:00")) }
fn range_or_default(start:Option<String>,end:Option<String>)->(String,String){let(d1,d2)=range_default();(start.unwrap_or(d1),end.unwrap_or(d2))}
// A task can have multiple sessions. Keep one row per task.
fn all_tasks(c: &Connection) -> Result<Vec<Task>, String> {
    let mut q = c
        .prepare(
            "SELECT t.id,t.project_id,t.folder_id,t.name,p.name,COALESCE(f.color,p.color),f.name,
            (r.id IS NOT NULL),COALESCE(r.source,'manual'),0.0,
            CASE WHEN COALESCE(f.billable,1)=0 THEN 0 ELSE COALESCE(f.rate,p.rate,0) END
       FROM tasks t JOIN projects p ON p.id=t.project_id
       LEFT JOIN folders f ON f.id=t.folder_id
       LEFT JOIN (SELECT MAX(id) id,task_id,source FROM entries WHERE end IS NULL GROUP BY task_id) r
              ON r.task_id=t.id
      ORDER BY p.name,f.name,t.name",
        )
        .map_err(|e| e.to_string())?;
    let rows = q
        .query_map([], |r| {
            let s = r.get::<_, f64>(9)?.round() as i64;
            let rate = r.get::<_, f64>(10)?;
            Ok(Task {
                id: r.get(0)?,
                project_id: r.get(1)?,
                folder_id: r.get(2)?,
                name: r.get(3)?,
                project: r.get(4)?,
                color: r.get(5)?,
                folder: r.get(6)?,
                running: r.get(7)?,
                source: r.get(8)?,
                seconds: s,
                rate,
                amount: s as f64 / 3600.0 * rate,
            })
        })
        .map_err(|e| e.to_string())?;
    rows.collect::<Result<Vec<_>, _>>()
        .map_err(|e| e.to_string())
}
fn all_entries(c: &Connection, start: &str, end: &str) -> Result<Vec<Entry>, String> {
    let current = now();
    let mut q = c
        .prepare(concat!(
            include_str!("period.sql"),
            "SELECT e.id,t.id,t.name,p.name,COALESCE(f.color,p.color),f.name,e.start,e.end,
            CASE WHEN COALESCE(f.billable,1)=0 THEN 0 ELSE COALESCE(f.rate,p.rate,0) END,e.source
       FROM period_entries e JOIN tasks t ON t.id=e.task_id
       JOIN projects p ON p.id=t.project_id
       LEFT JOIN folders f ON f.id=t.folder_id
      ORDER BY e.start DESC,e.id DESC"
        ))
        .map_err(|e| e.to_string())?;
    let rows = q
        .query_map(params![current, start, end], |r| {
            let s: String = r.get(6)?;
            let e: Option<String> = r.get(7)?;
            let rate: f64 = r.get(8)?;
            let seconds = seconds(
                s.as_str().max(start),
                Some(e.as_deref().unwrap_or(&current).min(end)),
            );
            Ok(Entry {
                id: r.get(0)?,
                task_id: r.get(1)?,
                task: r.get(2)?,
                project: r.get(3)?,
                color: r.get(4)?,
                folder: r.get(5)?,
                start: s,
                end: e,
                seconds,
                rate,
                amount: seconds as f64 / 3600.0 * rate,
                source: r.get(9)?,
            })
        })
        .map_err(|e| e.to_string())?;
    rows.collect::<Result<Vec<_>, _>>()
        .map_err(|e| e.to_string())
}
fn hierarchy(c:&Connection,tasks:&[Task])->Result<Vec<Project>,String>{
  let mut pq=c.prepare("SELECT id,name,color,rate,path FROM projects ORDER BY name COLLATE NOCASE").map_err(|e|e.to_string())?;
  let projects_raw=pq.query_map([],|r|Ok((r.get::<_,i64>(0)?,r.get::<_,String>(1)?,r.get::<_,String>(2)?,r.get::<_,f64>(3)?,r.get::<_,String>(4)?))).map_err(|e|e.to_string())?.collect::<Result<Vec<_>,_>>().map_err(|e|e.to_string())?;
  let mut fq=c.prepare("SELECT project_id,id,name,color,rate,billable FROM folders ORDER BY name COLLATE NOCASE").map_err(|e|e.to_string())?;
  let mut folders_by_project:HashMap<i64,Vec<(i64,String,Option<String>,Option<f64>,bool)>>=HashMap::new();
  for row in fq.query_map([],|r|Ok((r.get::<_,i64>(0)?,r.get::<_,i64>(1)?,r.get::<_,String>(2)?,r.get::<_,Option<String>>(3)?,r.get::<_,Option<f64>>(4)?,r.get::<_,bool>(5)?))).map_err(|e|e.to_string())?{
    let row=row.map_err(|e|e.to_string())?;folders_by_project.entry(row.0).or_default().push((row.1,row.2,row.3,row.4,row.5));
  }
  let mut tasks_by_project:HashMap<i64,Vec<Task>>=HashMap::new();
  for task in tasks{tasks_by_project.entry(task.project_id).or_default().push(task.clone())}
  let mut result=Vec::with_capacity(projects_raw.len());
  for(id,name,color,rate,path)in projects_raw{
    let project_tasks=tasks_by_project.remove(&id).unwrap_or_default();
    let seconds=project_tasks.iter().map(|t|t.seconds).sum::<i64>();
    let amount=project_tasks.iter().map(|t|t.amount).sum();
    let mut loose=Vec::new();let mut by_folder:HashMap<i64,Vec<Task>>=HashMap::new();
    for task in project_tasks{if let Some(fid)=task.folder_id{by_folder.entry(fid).or_default().push(task)}else{loose.push(task)}}
    let folders=folders_by_project.remove(&id).unwrap_or_default().into_iter().map(|(fid,fnm,fc,fr,fb)|{
      let ft=by_folder.remove(&fid).unwrap_or_default();let s=ft.iter().map(|t|t.seconds).sum::<i64>();
      Folder{id:fid,project_id:id,name:fnm,color:fc,rate:fr,billable:fb,seconds:s,amount:ft.iter().map(|t|t.amount).sum(),tasks:ft}
    }).collect();
    result.push(Project{id,name,color,rate,path,seconds,amount,folders,tasks:loose});
  }
  Ok(result)
}
fn usages(c:&Connection,start:&str,end:&str)->Result<Vec<Usage>,String>{let mut q=c.prepare("SELECT p.name,u.provider,u.model,SUM(u.input),SUM(u.output),SUM(u.cached) FROM usage u JOIN projects p ON p.id=u.project_id WHERE u.day>=substr(?,1,10) AND u.day<substr(?,1,10) GROUP BY p.id,u.provider,u.model ORDER BY p.name,u.provider,u.model").map_err(|e|e.to_string())?;let rows=q.query_map(params![start,end],|r|{let i=r.get(3)?;let o=r.get(4)?;let ca=r.get(5)?;Ok(Usage{project:r.get(0)?,provider:r.get(1)?,model:r.get(2)?,input:i,output:o,cached:ca,total:i+o+ca})}).map_err(|e|e.to_string())?;rows.collect::<Result<Vec<_>,_>>().map_err(|e|e.to_string())}
fn active_entries(c:&Connection,at:&str)->Result<Vec<Entry>,String>{
    let mut q=c.prepare(
        "SELECT e.id,e.task_id,t.name,p.name,COALESCE(f.color,p.color),f.name,e.start,e.source,
          CASE WHEN COALESCE(f.billable,1)=0 THEN 0 ELSE COALESCE(f.rate,p.rate,0) END
         FROM entries e JOIN tasks t ON t.id=e.task_id JOIN projects p ON p.id=t.project_id
         LEFT JOIN folders f ON f.id=t.folder_id WHERE e.end IS NULL ORDER BY (e.session='') DESC,e.id DESC").map_err(|e|e.to_string())?;
    let rows=q.query_map([], |r| {
            let start:String=r.get(6)?;
            let seconds=seconds(&start,Some(at));
            let rate:f64=r.get(8)?;
            Ok(Entry{id:r.get(0)?,task_id:r.get(1)?,task:r.get(2)?,project:r.get(3)?,
                color:r.get(4)?,folder:r.get(5)?,start,end:None,seconds,
                rate,amount:seconds as f64*rate/3600.0,source:r.get(7)?})
        }).map_err(|e|e.to_string())?;
    rows.collect::<Result<Vec<_>,_>>().map_err(|e|e.to_string())
}
fn change_seq(c:&Connection)->Result<i64,String>{c.query_row("SELECT COALESCE(MAX(seq),0) FROM changes",[],|r|r.get(0)).map_err(|e|e.to_string())}
/// Only the rows named by the change log are re-read. Anything that affects the
/// hierarchy, settings, usage or a pruned/unknown range falls back to a full
/// snapshot, so external edits and imports stay correct.
fn changes_since(c:&Connection,since:i64,start:&str,end:&str)->Result<ChangePatch,String>{
    // One read snapshot for the cursor, the change rows and the entries. A
    // concurrent commit is then either wholly visible or wholly after max, and
    // the next poll picks it up; pruning can never hide an unseen range.
    let tx=c.unchecked_transaction().map_err(|e|e.to_string())?;
    let max=change_seq(&tx)?;
    let full=|seq:i64| ChangePatch{full:true,change_seq:seq,entries:Vec::new(),deleted:Vec::new(),active:vec![],running:None,usage_changed:false};
    if since<=0||since>max{return Ok(full(max))}
    let min:i64=tx.query_row("SELECT COALESCE(MIN(seq),0) FROM changes",[],|r|r.get(0)).map_err(|e|e.to_string())?;
    if since<min.saturating_sub(1){return Ok(full(max))}
    let mut q=tx.prepare("SELECT entity,row_id FROM changes WHERE seq>? ORDER BY seq LIMIT 201").map_err(|e|e.to_string())?;
    let rows=q.query_map([since],|r|Ok((r.get::<_,String>(0)?,r.get::<_,i64>(1)?))).map_err(|e|e.to_string())?.collect::<Result<Vec<_>,_>>().map_err(|e|e.to_string())?;
    if rows.len()>200||rows.iter().any(|(entity,_)|entity!="entry"&&entity!="usage"){return Ok(full(max))}
    let usage_changed=rows.iter().any(|(entity,_)|entity=="usage");
    let mut ids:Vec<i64>=rows.into_iter().filter(|(entity,_)|entity=="entry").map(|(_,id)|id).collect();
    ids.sort_unstable();ids.dedup();
    let current=now();
    let mut entries=Vec::new();
    if !ids.is_empty(){
        let placeholders=ids.iter().map(|_|"?").collect::<Vec<_>>().join(",");
        let sql=format!("SELECT e.id,t.id,t.name,p.name,COALESCE(f.color,p.color),f.name,e.start,e.end,
            CASE WHEN COALESCE(f.billable,1)=0 THEN 0 ELSE COALESCE(f.rate,p.rate,0) END,e.source
           FROM entries e JOIN tasks t ON t.id=e.task_id JOIN projects p ON p.id=t.project_id
           LEFT JOIN folders f ON f.id=t.folder_id
          WHERE e.id IN ({placeholders}) AND COALESCE(e.end,?)>? AND e.start<?");
        let mut stmt=tx.prepare(&sql).map_err(|e|e.to_string())?;
        let mut values:Vec<rusqlite::types::Value>=ids.iter().map(|id|rusqlite::types::Value::Integer(*id)).collect();
        values.push(rusqlite::types::Value::Text(current.clone()));
        values.push(rusqlite::types::Value::Text(start.to_owned()));
        values.push(rusqlite::types::Value::Text(end.to_owned()));
        let mapped=stmt.query_map(rusqlite::params_from_iter(values),|r|{
            let s:String=r.get(6)?;let e:Option<String>=r.get(7)?;let rate:f64=r.get(8)?;
            let seconds=seconds(s.as_str().max(start),Some(e.as_deref().unwrap_or(&current).min(end)));
            Ok(Entry{id:r.get(0)?,task_id:r.get(1)?,task:r.get(2)?,project:r.get(3)?,
                color:r.get(4)?,folder:r.get(5)?,start:s,end:e,seconds,
                rate,amount:seconds as f64*rate/3600.0,source:r.get(9)?})
        }).map_err(|e|e.to_string())?;
        entries=mapped.collect::<Result<Vec<_>,_>>().map_err(|e|e.to_string())?;
    }
    let deleted=ids.into_iter().filter(|id|!entries.iter().any(|entry|entry.id==*id)).collect();
    let active=active_entries(&tx,&now())?;
    Ok(ChangePatch{full:false,change_seq:max,entries,deleted,running:active.first().cloned(),active,usage_changed})
}
#[tauri::command] async fn snapshot_since(since:i64,start:String,end:String)->Result<ChangePatch,String>{
    tauri::async_runtime::spawn_blocking(move||{let c=db()?;changes_since(&c,since,&start,&end)}).await.map_err(|e|e.to_string())?
}
#[tauri::command]
async fn snapshot(start:Option<String>,end:Option<String>,usage:Option<bool>)->Result<Snapshot,String>{
    let (a,b)=range_or_default(start,end);
    if usage.unwrap_or(true){request_usage_scan();}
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
    let active=active_entries(&tx,&now())?;
    let parallel=if usage.unwrap_or(true){parallel::measure(&entries,&a)}else{Default::default()};
    let projects=hierarchy(&tx,&tasks)?;
    let usage=if usage.unwrap_or(true){usages(&tx,&a,&b)?}else{Vec::new()};
    let settings=read_settings(&tx);
    let change_seq=change_seq(&tx)?;
    Ok(Snapshot{projects,tasks,entries,usage,parallel,running:active.first().cloned(),active,start:a,end:b,settings,change_seq})
}
#[derive(Serialize,Clone)] struct Totals { seconds:i64, amount:f64 }
impl Totals{fn add(&mut self,seconds:i64,rate:f64){self.seconds+=seconds;self.amount+=seconds as f64*rate/3600.0;}}
#[derive(Serialize)] struct PopoverSnapshot { tasks:Vec<Task>, recent:Vec<Task>, active:Vec<Entry>,running:Option<Entry>, today:Totals, week:Totals, month:Totals, start:String, end:String, settings:Settings }
fn fmt_dt(value:NaiveDateTime)->String{value.format("%Y-%m-%d %H:%M:%S").to_string()}
#[derive(Clone,Copy)]
struct PopoverBounds{today:NaiveDateTime,week:NaiveDateTime,month:NaiveDateTime,next_week:NaiveDateTime,next_month:NaiveDateTime}
impl PopoverBounds{
  fn at(now:NaiveDateTime)->Self{
    let today=now.date().and_hms_opt(0,0,0).unwrap_or(now);
    let week=today-Duration::days(now.weekday().num_days_from_monday() as i64);
    let month=NaiveDate::from_ymd_opt(now.year(),now.month(),1).unwrap_or(now.date()).and_hms_opt(0,0,0).unwrap_or(now);
    let next_month=if now.month()==12{NaiveDate::from_ymd_opt(now.year()+1,1,1)}else{NaiveDate::from_ymd_opt(now.year(),now.month()+1,1)}.unwrap_or(now.date()).and_hms_opt(0,0,0).unwrap_or(now);
    Self{today,week,month,next_week:week+Duration::days(7),next_month}
  }
  fn range(&self)->(NaiveDateTime,NaiveDateTime){(self.week.min(self.month),self.next_week.max(self.next_month))}
}
fn clipped_seconds(a:NaiveDateTime,b:NaiveDateTime,from:NaiveDateTime,to:NaiveDateTime)->i64{(b.min(to)-a.max(from)).num_seconds().max(0)}
fn popover_data_at(c:&Connection,now:NaiveDateTime)->Result<PopoverSnapshot,String>{
  let bounds=PopoverBounds::at(now);let(from,to)=bounds.range();
  let mut tasks=all_tasks(c)?;
  let mut by_id:HashMap<i64,&mut Task>=tasks.iter_mut().map(|task|(task.id,task)).collect();
  let mut recent_ids=Vec::with_capacity(5);
  let tomorrow=bounds.today+Duration::days(1);
  let mut today=Totals{seconds:0,amount:0.0};let mut week=Totals{seconds:0,amount:0.0};let mut month=Totals{seconds:0,amount:0.0};
  let mut q=c.prepare(concat!(include_str!("period.sql"),
    "SELECT task_id,start,end FROM period_entries ORDER BY start DESC,id DESC")).map_err(|e|e.to_string())?;
  let rows=q.query_map(params![fmt_dt(now),fmt_dt(from),fmt_dt(to)],|r|Ok((r.get::<_,i64>(0)?,r.get::<_,String>(1)?,r.get::<_,Option<String>>(2)?))).map_err(|e|e.to_string())?;
  for row in rows{
    let(task_id,start,end)=row.map_err(|e|e.to_string())?;
    let Some(a)=stored_time(&start) else{continue};
    let b=end.as_deref().and_then(stored_time).unwrap_or(now);
    if b<=a{continue}
    let Some(task)=by_id.get_mut(&task_id) else{continue};
    let rate=task.rate;
    let month_seconds=clipped_seconds(a,b,bounds.month,bounds.next_month);
    task.seconds+=month_seconds;
    task.amount+=month_seconds as f64*rate/3600.0;
    today.add(clipped_seconds(a,b,bounds.today,tomorrow),rate);
    week.add(clipped_seconds(a,b,bounds.week,bounds.next_week),rate);
    month.add(month_seconds,rate);
    if recent_ids.len()<5 && !recent_ids.contains(&task_id){recent_ids.push(task_id)}
  }
  drop(q);
  drop(by_id);
  let recent=recent_ids.into_iter().filter_map(|id|tasks.iter().find(|task|task.id==id).cloned()).collect();
  let active=active_entries(c,&fmt_dt(now))?;
  let settings=read_settings(c);
  Ok(PopoverSnapshot{tasks,recent,running:active.first().cloned(),active,today,week,month,start:fmt_dt(from),end:fmt_dt(to),settings})
}
fn popover_data()->Result<PopoverSnapshot,String>{let c=db()?;popover_data_at(&c,Local::now().naive_local())}
#[tauri::command] async fn popover_snapshot()->Result<PopoverSnapshot,String>{tauri::async_runtime::spawn_blocking(popover_data).await.map_err(|e|e.to_string())?}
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
        request_usage_scan();
    }
    Ok(target)
}
#[tauri::command] fn delete_project(id:i64)->Result<(),String>{db()?.execute("DELETE FROM projects WHERE id=?",[id]).map(|_|()).map_err(|e|e.to_string())}
#[tauri::command] fn save_folder(id:Option<i64>,project_id:i64,name:String,color:Option<String>,rate:Option<f64>,billable:bool)->Result<i64,String>{let n=name.trim();if n.is_empty(){return Err("Folder name is required".into())}write_folder(&db()?,id,project_id,n,color,rate,billable)}
fn write_folder(c:&Connection,id:Option<i64>,project_id:i64,n:&str,color:Option<String>,rate:Option<f64>,billable:bool)->Result<i64,String>{if let Some(id)=id{let tx=c.unchecked_transaction().map_err(|e|e.to_string())?;tx.execute("UPDATE folders SET project_id=?,name=?,color=?,rate=?,billable=? WHERE id=?",params![project_id,n,color,rate,billable,id]).map_err(|e|e.to_string())?;
  // A folder's tasks follow it to its new project, or the tree would lose them.
  tx.execute("UPDATE tasks SET project_id=? WHERE folder_id=?",params![project_id,id]).map_err(|e|e.to_string())?;tx.commit().map_err(|e|e.to_string())?;Ok(id)}else{c.execute("INSERT INTO folders(project_id,name,color,rate,billable) VALUES(?,?,?,?,?)",params![project_id,n,color,rate,billable]).map_err(|e|e.to_string())?;Ok(c.last_insert_rowid())}}
#[tauri::command] fn delete_folder(id:i64)->Result<(),String>{db()?.execute("DELETE FROM folders WHERE id=?",[id]).map(|_|()).map_err(|e|e.to_string())}
#[tauri::command] fn save_task(id:Option<i64>,project_id:i64,folder_id:Option<i64>,name:String)->Result<i64,String>{let n=name.trim();if n.is_empty(){return Err("Task name is required".into())}write_task(&db()?,id,project_id,folder_id,n)}
// A folder from another project is dropped, so a task moved to a new project leaves its old folder.
fn write_task(c:&Connection,id:Option<i64>,project_id:i64,folder_id:Option<i64>,n:&str)->Result<i64,String>{if let Some(id)=id{c.execute("UPDATE tasks SET project_id=?1,folder_id=(SELECT id FROM folders WHERE id=?2 AND project_id=?1),name=?3 WHERE id=?4",params![project_id,folder_id,n,id]).map_err(|e|e.to_string())?;Ok(id)}else{c.execute("INSERT INTO tasks(project_id,folder_id,name) VALUES(?1,(SELECT id FROM folders WHERE id=?2 AND project_id=?1),?3)",params![project_id,folder_id,n]).map_err(|e|e.to_string())?;Ok(c.last_insert_rowid())}}
#[tauri::command] fn delete_task(id:i64)->Result<(),String>{db()?.execute("DELETE FROM tasks WHERE id=?",[id]).map(|_|()).map_err(|e|e.to_string())}
#[tauri::command] fn start_timer(task_id:i64)->Result<(),String>{let mut c=db()?;let tx=c.transaction().map_err(|e|e.to_string())?;let n=now();tx.execute("UPDATE entries SET end=MAX(start,?) WHERE end IS NULL AND session=''",[&n]).map_err(|e|e.to_string())?;tx.execute("INSERT INTO entries(task_id,start,end,source,last_activity) VALUES(?,?,NULL,'manual',NULL)",params![task_id,n]).map_err(|e|e.to_string())?;tx.commit().map_err(|e|e.to_string())}
#[tauri::command] fn stop_timer(id:i64)->Result<(),String>{db()?.execute("UPDATE entries SET end=MAX(start,?) WHERE end IS NULL AND id=?",params![now(),id]).map(|_|()).map_err(|e|e.to_string())}
#[tauri::command] fn add_entry(task_id:i64,start:String,end:String)->Result<i64,String>{let(s,e)=clamp_entry(start,Some(end))?;let c=db()?;c.execute("INSERT INTO entries(task_id,start,end,source) VALUES(?,?,?,'manual')",params![task_id,s,e]).map_err(|e|e.to_string())?;Ok(c.last_insert_rowid())}
#[tauri::command] fn update_entry(id:i64,task_id:i64,start:String,end:Option<String>)->Result<(),String>{let(s,e)=clamp_entry(start,end)?;db()?.execute("UPDATE entries SET task_id=?,start=?,end=? WHERE id=?",params![task_id,s,e,id]).map(|_|()).map_err(|e|e.to_string())}
#[tauri::command] fn delete_entry(id:i64)->Result<(),String>{db()?.execute("DELETE FROM entries WHERE id=?",[id]).map(|_|()).map_err(|e|e.to_string())}
#[tauri::command] fn save_setting(key:String,value:String)->Result<(),String>{let allowed=["theme","currency","language","idle_minutes","zoom","contrast","reduce_transparency","opencode_timer"];let qa_allowed=cfg!(debug_assertions)&&key=="qa_dense_scroll_proof";if !allowed.contains(&key.as_str())&&!qa_allowed{return Err("Unknown setting".into())}db()?.execute("INSERT INTO settings(key,value) VALUES(?,?) ON CONFLICT(key) DO UPDATE SET value=excluded.value",params![key,value]).map(|_|()).map_err(|e|e.to_string())?;if key=="opencode_timer"||key=="idle_minutes"{wake_maintenance()}Ok(())}
#[tauri::command] fn export_csv(start:String,end:String)->Result<String,String>{let c=db()?;let entries=all_entries(&c,&start,&end)?;let overlaps=parallel::measure(&entries,&start);let currency=setting(&c,"currency","USD");let sep=if ["BRL","EUR","ARS","DE","FR"].contains(&currency.as_str()){";"}else{","};let mut out=vec![format!("Date{sep}Start time{sep}End time{sep}Project{sep}Folder{sep}Task{sep}Hours{sep}Amount ({currency}){sep}Hours in parallel")];for e in entries{let vals=[e.start[..10].to_string(),e.start[11..].to_string(),e.end.as_deref().unwrap_or("").get(11..).unwrap_or("").to_string(),e.project,e.folder.unwrap_or_default(),e.task,format!("{:.2}",e.seconds as f64/3600.0),format!("{:.2}",e.amount),format!("{:.2}",overlaps.each.get(&e.id).copied().unwrap_or(0) as f64/3600.)];out.push(vals.iter().map(|v|csv_field(v,sep)).collect::<Vec<_>>().join(sep));}Ok(out.join("\r\n")+"\r\n")}
fn csv_field(v:&str,sep:&str)->String{let v=if v.chars().next().map(|x|"=+-@\t\r".contains(x)).unwrap_or(false){format!("'{v}")}else{v.to_owned()};if v.contains(sep)||v.contains('"')||v.contains('\n')||v.contains('\r'){format!("\"{}\"",v.replace('"',"\"\""))}else{v}}
#[tauri::command] async fn report(start:String,end:String)->Result<Snapshot,String>{snapshot(Some(start),Some(end),None).await}
#[tauri::command] fn import_timemator(path:String)->Result<usize,String>{import_timemator_db(&path)}
#[tauri::command] async fn agent_status()->Vec<&'static str>{integrations::status()}
#[tauri::command] async fn agent_setup(agent:String)->Result<String,String>{integrations::setup(&agent)}
fn import_timemator_db(path:&str)->Result<usize,String>{let src=Path::new(path);if !src.exists(){return Err(format!("Timemator database not found: {path}"))}let tmp=data_root().join("import-tmp");fs::create_dir_all(&tmp).map_err(|e|e.to_string())?;let dst=tmp.join("timemator.sqlite");for ext in ["","-wal","-shm"]{let from=PathBuf::from(format!("{path}{ext}"));let to=PathBuf::from(format!("{}{ext}",dst.display()));if from.exists(){fs::copy(from,to).map_err(|e|e.to_string())?;}}let source=Connection::open(&dst).map_err(|e|e.to_string())?;let mut stmt=source.prepare("WITH RECURSIVE up(task,node,parent) AS (SELECT Z_PK,Z_PK,ZPARENT FROM ZNODE UNION ALL SELECT up.task,n.Z_PK,n.ZPARENT FROM up JOIN ZNODE n ON n.Z_PK=up.parent) SELECT coalesce(root.ZNAME,''),coalesce(t.ZNAME,''),CASE WHEN t.ZPARENT<>root.Z_PK THEN parent.ZNAME END,s.ZBEGIN+978307200,s.ZEND+978307200,CASE WHEN root.ZHOURLYRATEISSET=1 THEN root.ZHOURLYRATE END FROM ZSESSION s JOIN ZNODE t ON t.Z_PK=s.ZTASK JOIN up ON up.task=t.Z_PK AND up.parent IS NULL JOIN ZNODE root ON root.Z_PK=up.node LEFT JOIN ZNODE parent ON parent.Z_PK=t.ZPARENT WHERE s.ZEND IS NOT NULL ORDER BY s.ZBEGIN").map_err(|e|format!("Unsupported Timemator database: {e}"))?;let rows=stmt.query_map([],|r|Ok((r.get::<_,String>(0)?,r.get::<_,String>(1)?,r.get::<_,Option<String>>(2)?,r.get::<_,f64>(3)?,r.get::<_,f64>(4)?,r.get::<_,Option<f64>>(5)?))).map_err(|e|e.to_string())?.collect::<Result<Vec<_>,_>>().map_err(|e|e.to_string())?;let mut c=db()?;let tx=c.transaction().map_err(|e|e.to_string())?;let mut added=0;for(project,task,folder,start,end,rate)in rows{let pid=insert_project(&tx,&project,rate.unwrap_or(0.0))?;let fid=if let Some(name)=folder{Some(insert_folder(&tx,pid,&name)?)}else{None};let tid=insert_task(&tx,pid,fid,&task)?;let a=Local.timestamp_opt(start as i64,0).single().map(|d|d.naive_local().format("%Y-%m-%d %H:%M:%S").to_string()).unwrap_or_default();let b=Local.timestamp_opt(end as i64,0).single().map(|d|d.naive_local().format("%Y-%m-%d %H:%M:%S").to_string()).unwrap_or_default();let exists:bool=tx.query_row("SELECT EXISTS(SELECT 1 FROM entries WHERE task_id=? AND abs((julianday(start)-julianday(?))*86400)<1)",params![tid,a],|r|r.get(0)).unwrap_or(false);if !exists&&b>a{tx.execute("INSERT INTO entries(task_id,start,end) VALUES(?,?,?)",params![tid,a,b]).map_err(|e|e.to_string())?;added+=1;}}tx.commit().map_err(|e|e.to_string())?;let _=fs::remove_dir_all(tmp);Ok(added)}
fn insert_project(tx:&Transaction<'_>,name:&str,rate:f64)->Result<i64,String>{if let Some(id)=tx.query_row("SELECT id FROM projects WHERE name=? COLLATE NOCASE",[name],|r|r.get(0)).optional().map_err(|e|e.to_string())?{return Ok(id)}tx.execute("INSERT INTO projects(name,rate) VALUES(?,?)",params![name,rate]).map_err(|e|e.to_string())?;Ok(tx.last_insert_rowid())}
fn insert_folder(tx:&Transaction<'_>,pid:i64,name:&str)->Result<i64,String>{if let Some(id)=tx.query_row("SELECT id FROM folders WHERE project_id=? AND name=? COLLATE NOCASE",params![pid,name],|r|r.get(0)).optional().map_err(|e|e.to_string())?{return Ok(id)}tx.execute("INSERT INTO folders(project_id,name) VALUES(?,?)",params![pid,name]).map_err(|e|e.to_string())?;Ok(tx.last_insert_rowid())}
fn insert_task(tx:&Transaction<'_>,pid:i64,fid:Option<i64>,name:&str)->Result<i64,String>{if let Some(id)=tx.query_row("SELECT id FROM tasks WHERE project_id=? AND folder_id IS ? AND name=? COLLATE NOCASE",params![pid,fid,name],|r|r.get(0)).optional().map_err(|e|e.to_string())?{return Ok(id)}tx.execute("INSERT INTO tasks(project_id,folder_id,name) VALUES(?,?,?)",params![pid,fid,name]).map_err(|e|e.to_string())?;Ok(tx.last_insert_rowid())}

fn normalize_path(p:&str)->String{p.trim_end_matches(['\\','/']).replace('/',"\\").to_lowercase()}
fn project_for_path(c:&Connection,path:&str)->Result<Option<(i64,String)>,String>{let cwd=normalize_path(path);let mut q=c.prepare("SELECT id,name,path FROM projects WHERE path<>''").map_err(|e|e.to_string())?;let rows=q.query_map([],|r|Ok((r.get::<_,i64>(0)?,r.get::<_,String>(1)?,r.get::<_,String>(2)?))).map_err(|e|e.to_string())?.collect::<Result<Vec<_>,_>>().map_err(|e|e.to_string())?;Ok(rows.into_iter().filter(|(_,_,p)|{let root=normalize_path(p);cwd==root||cwd.starts_with(&(root+"\\"))}).max_by_key(|(_,_,p)|normalize_path(p).len()).map(|(i,n,_)|(i,n)))}
#[tauri::command] fn heartbeat(cwd:&str)->Result<(),String>{let c=db()?;let(pid,_)=project_for_path(&c,cwd)?.ok_or_else(||format!("No TimeCounter project is linked to {cwd}"))?;let current=c.query_row("SELECT e.id,t.project_id,e.source FROM entries e JOIN tasks t ON t.id=e.task_id WHERE e.end IS NULL AND e.session=''",[],|r|Ok((r.get::<_,i64>(0)?,r.get::<_,i64>(1)?,r.get::<_,String>(2)?))).optional().map_err(|e|e.to_string())?;let stamp=now();if let Some((entry,project,source))=current{if source!="claude"{return Ok(())}if project==pid&&source=="claude"{c.execute("UPDATE entries SET last_activity=? WHERE id=?",params![stamp,entry]).map_err(|e|e.to_string())?;wake_maintenance();return Ok(())}c.execute("UPDATE entries SET end=MAX(start,?) WHERE end IS NULL AND session=''",[&stamp]).map_err(|e|e.to_string())?;}let tid=c.query_row("SELECT t.id FROM tasks t WHERE t.project_id=? ORDER BY (SELECT MAX(start) FROM entries e WHERE e.task_id=t.id) DESC LIMIT 1",[pid],|r|r.get::<_,i64>(0)).optional().map_err(|e|e.to_string())?.unwrap_or_else(||{c.execute("INSERT INTO tasks(project_id,name) VALUES(?,'General')",[pid]).ok();c.last_insert_rowid()});c.execute("INSERT INTO entries(task_id,start,source,last_activity) VALUES(?,?,'claude',?)",params![tid,stamp,stamp]).map_err(|e|e.to_string())?;wake_maintenance();Ok(())}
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
 let running=c.query_row("SELECT e.id,e.source,t.project_id,e.start,coalesce(e.last_activity,e.start) FROM entries e JOIN tasks t ON t.id=e.task_id WHERE e.end IS NULL ORDER BY (e.session='') DESC",[],|r|Ok((r.get::<_,i64>(0)?,r.get::<_,String>(1)?,r.get::<_,i64>(2)?,r.get::<_,String>(3)?,r.get::<_,String>(4)?))).optional().map_err(|e|e.to_string())?;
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
fn opencode_auto_tick(c:&Connection)->Result<bool,String>{
 if setting(c,"opencode_timer","0")!="1"{return Ok(false)}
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
 Ok(true)
}
fn wake_maintenance(){let(m,c)=&MAINTENANCE_SIGNAL;if let Ok(mut pending)=m.lock(){*pending=true;}c.notify_all();}
fn request_usage_scan(){let(m,c)=&USAGE_SIGNAL;if let Ok(mut pending)=m.lock(){*pending=true;}c.notify_all();}
fn wait_signal(signal:&(Mutex<bool>,Condvar),timeout:StdDuration){
 let(m,c)=signal;let mut pending=m.lock().unwrap_or_else(|p|p.into_inner());
 if !*pending{let (guard,_)=c.wait_timeout(pending,timeout).unwrap_or_else(|p|p.into_inner());pending=guard;}
 *pending=false;
}
fn maintenance_worker(){std::thread::spawn(||{
 loop{
  let mut active=false;
  if let Ok(c)=db(){
   let limit=setting(&c,"idle_minutes","10").parse::<i64>().unwrap_or(10).clamp(1,240);
   let running=c.prepare("SELECT id,start,last_activity FROM entries WHERE end IS NULL AND source IN ('claude','codex','opencode')").and_then(|mut q|{
     let rows=q.query_map([],|r|Ok((r.get::<_,i64>(0)?,r.get::<_,String>(1)?,r.get::<_,Option<String>>(2)?)))?;
     rows.collect::<Result<Vec<_>,_>>()
   }).unwrap_or_default();
   for (id,start,last) in running{
    active=true;
    if let Some(last)=last{if let Some(when)=dt(&last){if Local::now().naive_local()-when>Duration::minutes(limit){if last<=start{let _=c.execute("DELETE FROM entries WHERE id=? AND end IS NULL AND last_activity=?",params![id,last]);}else{let _=c.execute("UPDATE entries SET end=? WHERE id=? AND end IS NULL AND last_activity=?",params![last,id,last]);}}}}}
   if let Ok(enabled)=opencode_auto_tick(&c){active=active||enabled}
   // Drop the connection before sleeping so no page cache stays resident at rest.
  }
  // One shared check once per 15s while a timer is active and only once per 30s at rest.
  wait_signal(&MAINTENANCE_SIGNAL,StdDuration::from_secs(if active{15}else{30}));
 }
});}

fn file_signature(path:&Path,size:u64)->String{let Ok(mut f)=File::open(path)else{return String::new()};let mut buf=[0u8;256];let want=size.min(buf.len() as u64) as usize;let Ok(n)=f.read(&mut buf[..want])else{return String::new()};let mut h=DefaultHasher::new();buf[..n].hash(&mut h);format!("{:016x}",h.finish())}
fn project_paths(c:&Connection)->Result<Vec<(String,i64)>,String>{let mut q=c.prepare("SELECT id,path FROM projects WHERE path<>''").map_err(|e|e.to_string())?;let rows=q.query_map([],|r|Ok((r.get::<_,i64>(0)?,r.get::<_,String>(1)?))).map_err(|e|e.to_string())?;Ok(rows.filter_map(|r|r.ok()).map(|(id,p)|(normalize_path(&p),id)).collect())}
fn match_project(paths:&[(String,i64)],cwd:&str)->Option<i64>{let n=normalize_path(cwd);paths.iter().filter(|(root,_)|{n==*root||n.strip_prefix(root).is_some_and(|s|s.starts_with('\\'))}).max_by_key(|(root,_)|root.len()).map(|(_,id)|*id)}
fn usage_scan_pass_conn(app:&tauri::AppHandle,c:&mut Connection)->Result<(bool,usize),String>{if USAGE_SCAN_RUNNING.swap(true,Ordering::SeqCst){return Ok((false,0))}let result=usage_scan_pass_inner(app,c);USAGE_SCAN_RUNNING.store(false,Ordering::SeqCst);result}
fn usage_scan_pass_inner(app:&tauri::AppHandle,c:&mut Connection)->Result<(bool,usize),String>{
 let paths=project_paths(c)?;
 if paths.is_empty(){return Ok((false,0))}
 let roots=[("Claude Code",integrations::agent_dir("claude")?.join("projects")),("Codex",integrations::agent_dir("codex")?.join("sessions"))];
 let mut files=Vec::new();for(provider,root)in roots{if let Ok(walk)=walkdir(&root){for p in walk{files.push((provider,p));}}}

 let budget:u64=32*1024*1024;
 let per_file:u64=4*1024*1024;let mut spent=0u64;let (mut inserted,mut more)=opencode::scan(c,&paths).unwrap_or((0,false));
 for(provider,path)in files{if spent>=budget{more=true;break}if let Ok((n,complete))=scan_usage_file(c,provider,&path,&paths,&mut spent,per_file){inserted+=n;if !complete{more=true}}}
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

fn show_panel(app:&tauri::AppHandle){request_usage_scan();show_panel_route(app,None)}
fn window_background()->tauri::window::Color{let dark=db().ok().and_then(|c|c.query_row("SELECT value FROM settings WHERE key='theme'",[],|r|r.get::<_,String>(0)).ok()).map(|t|t=="dark").unwrap_or(false);if dark{tauri::window::Color(32,33,32,255)}else{tauri::window::Color(247,247,246,255)}}
fn show_panel_route(app:&tauri::AppHandle,page:Option<&str>){if let Some(w)=app.get_webview_window("main"){if page.is_none(){let _=w.show();let _=w.set_focus();return}let _=w.close();}let requested=if cfg!(debug_assertions){std::env::var("TIMECOUTER_CAPTURE_PAGE").ok()}else{None};let base=match requested.as_deref(){Some("Timeline")=>"index.html?page=Timeline",Some("Reports")=>"index.html?page=Reports",Some("Settings")=>"index.html?page=Settings",Some("popover")=>"index.html?popover=1",_=>if page==Some("Settings"){"index.html?page=Settings"}else{"index.html"}};let vertical=if cfg!(debug_assertions){std::env::var("TIMECOUTER_CAPTURE_VERTICAL_ZOOM").ok().filter(|v|["80","100","150"].contains(&v.as_str()))}else{None};let route=if requested.as_deref()==Some("Timeline"){format!("{base}{}",vertical.map(|v|format!("&verticalZoom={v}")).unwrap_or_default())}else if cfg!(debug_assertions)&&std::env::var_os("TIMECOUTER_CAPTURE_SCROLL_QA").is_some(){format!("{base}?qaScroll=1")}else{base.to_string()};let popover=requested.as_deref()==Some("popover");let (width,height,minw,minh)=if popover{(356.0,600.0,340.0,560.0)}else{(1180.0,720.0,1040.0,620.0)};let mut builder=WebviewWindowBuilder::new(app,"main",WebviewUrl::App(route.into())).title("TimeCounter").inner_size(width,height).min_inner_size(minw,minh).center();if popover{builder=builder.decorations(false)}else{builder=builder.decorations(false).background_color(window_background()).shadow(true)}#[cfg(debug_assertions)]if let Ok(port)=std::env::var("TIMECOUTER_CDP_PORT"){builder=builder.additional_browser_args(&format!("--remote-debugging-port={port}"));}#[cfg(debug_assertions)]if !popover&&std::env::var_os("TIMECOUTER_STARTUP_QA").is_some(){let epoch=std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d|d.as_millis()).unwrap_or(0);builder=builder.initialization_script(startup_probe_script(epoch));}if std::env::var_os("TIMECOUTER_AUTOTEST").is_some(){builder=builder.visible(false)}if let Ok(w)=builder.build(){if std::env::var_os("TIMECOUTER_AUTOTEST").is_none(){let _=w.show();let _=w.set_focus();}}}
fn now_ms()->u64{std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d|d.as_millis() as u64).unwrap_or(0)}
const POPOVER_RELEASE_GRACE_MS:u64=20_000;
const POPOVER_REOPEN_GUARD_MS:u64=350;
#[derive(Clone,Copy,PartialEq,Debug)]
enum PopoverClick{Hide,Ignore,Show}
fn popover_click_action(visible:bool,hidden_for_ms:u64)->PopoverClick{
  if visible{PopoverClick::Hide}else if hidden_for_ms<POPOVER_REOPEN_GUARD_MS{PopoverClick::Ignore}else{PopoverClick::Show}
}
fn popover_release_due(deadline:u64,now:u64,armed_epoch:u64,current_epoch:u64,visible:bool,pinned:bool)->bool{
  deadline!=0&&now>=deadline&&armed_epoch==current_epoch&&!visible&&!pinned
}
fn cancel_popover_release(){POPOVER_EPOCH.fetch_add(1,Ordering::SeqCst);POPOVER_RELEASE_AT.store(0,Ordering::SeqCst);}
fn schedule_popover_release(window:&tauri::WebviewWindow){
  let epoch=POPOVER_EPOCH.fetch_add(1,Ordering::SeqCst)+1;
  POPOVER_RELEASE_EPOCH.store(epoch,Ordering::SeqCst);
  let deadline=now_ms().saturating_add(POPOVER_RELEASE_GRACE_MS);
  POPOVER_RELEASE_AT.store(deadline,Ordering::SeqCst);
  let app=window.app_handle().clone();
  // One short-lived thread per hide: it sleeps straight to the deadline instead of
  // waking the tray four times a second for the lifetime of the process.
  std::thread::spawn(move||{
    let wait=deadline.saturating_sub(now_ms());
    std::thread::sleep(StdDuration::from_millis(wait));
    if POPOVER_RELEASE_AT.load(Ordering::SeqCst)!=deadline{return}
    let now=now_ms();
    let armed=POPOVER_RELEASE_EPOCH.load(Ordering::SeqCst);
    let visible=app.get_webview_window("popover").and_then(|popover|popover.is_visible().ok()).unwrap_or(false);
    let due=popover_release_due(deadline,now,armed,POPOVER_EPOCH.load(Ordering::SeqCst),visible,POPOVER_PINNED.load(Ordering::SeqCst));
    if due{
      POPOVER_RELEASE_AT.store(0,Ordering::SeqCst);
      if let Some(popover)=app.get_webview_window("popover"){let _=popover.close();}
    }else{POPOVER_RELEASE_AT.store(0,Ordering::SeqCst);}
  });
}
fn hide_popover_now(window:&tauri::WebviewWindow){if window.is_visible().unwrap_or(false){let _=window.hide();POPOVER_HIDDEN_AT.store(now_ms(),Ordering::SeqCst);schedule_popover_release(window);}}
fn popover_placement(app:&tauri::AppHandle,rect:Option<&Rect>,cursor:Option<PhysicalPosition<f64>>,actual:Option<(f64,f64)>)->(i32,i32,f64){
  let(ix,iy,iw,ih)=rect.map(|r|{let(x,y)=match r.position{Position::Physical(p)=>(p.x as f64,p.y as f64),Position::Logical(p)=>(p.x,p.y)};let(w,h)=match r.size{Size::Physical(s)=>(s.width as f64,s.height as f64),Size::Logical(s)=>(s.width,s.height)};(x,y,w,h)}).unwrap_or((0.0,0.0,0.0,0.0));
  let(cx,cy)=cursor.map(|p|(p.x,p.y)).unwrap_or((ix+iw/2.0,iy+ih/2.0));
  let monitor=app.monitor_from_point(cx,cy).ok().flatten().or_else(||app.monitor_from_point(ix+iw/2.0,iy+ih/2.0).ok().flatten()).or_else(||app.primary_monitor().ok().flatten());
  let Some(monitor)=monitor else{return(0,0,600.0)};
  let scale=monitor.scale_factor().max(1.0);let work=monitor.work_area();
  popover_geometry((work.position.x as f64,work.position.y as f64,work.size.width as f64,work.size.height as f64),scale,(ix,iy,iw,ih),actual)
}
fn popover_geometry(work:(f64,f64,f64,f64),scale:f64,icon:(f64,f64,f64,f64),actual:Option<(f64,f64)>)->(i32,i32,f64){
  let(wx,wy,ww,wh)=work;let(ix,iy,iw,ih)=icon;let scale=scale.max(1.0);let gap=8.0*scale;
  let width=actual.map(|size|size.0).unwrap_or(356.0*scale).min((ww-gap*2.0).max(280.0*scale));let height=actual.map(|size|size.1).unwrap_or(600.0*scale).min((wh-gap*2.0).max(420.0*scale));
  let mut x=ix+iw-width;let mut y=iy-height-gap;
  if iy+ih<=wy+2.0{y=iy+ih+gap}
  else if iy<wy+wh-2.0{y=iy+ih/2.0-height/2.0;if ix+iw/2.0<wx+ww/2.0{x=ix+iw+gap}else{x=ix-width-gap}}
  let max_x=(wx+ww-width-gap).max(wx+gap);let max_y=(wy+wh-height-gap).max(wy+gap);
  x=x.clamp(wx+gap,max_x);y=y.clamp(wy+gap,max_y);
  (x.round() as i32,y.round() as i32,(height/scale).round())
}
fn place_popover(window:&tauri::WebviewWindow,app:&tauri::AppHandle,rect:Option<&Rect>,cursor:Option<PhysicalPosition<f64>>){
  let(_,_,height)=popover_placement(app,rect,cursor,None);
  let _=window.set_size(Size::Logical(LogicalSize::new(356.0,height)));
  let actual=window.outer_size().ok().map(|size|(size.width as f64,size.height as f64));
  let(x,y,_)=popover_placement(app,rect,cursor,actual);
  let _=window.set_position(Position::Physical(PhysicalPosition::new(x,y)));
}
fn show_popover_at(app:&tauri::AppHandle,rect:Rect,cursor:PhysicalPosition<f64>){
  if let Some(w)=app.get_webview_window("popover"){
    let action=popover_click_action(w.is_visible().unwrap_or(false),now_ms().saturating_sub(POPOVER_HIDDEN_AT.load(Ordering::SeqCst)));
    if action==PopoverClick::Hide{hide_popover_now(&w);return}
    if action==PopoverClick::Ignore{return}
    cancel_popover_release();
    place_popover(&w,app,Some(&rect),Some(cursor));
    let _=w.set_always_on_top(POPOVER_PINNED.load(Ordering::SeqCst));
    if std::env::var_os("TIMECOUTER_AUTOTEST").is_none(){let _=w.show();let _=w.set_focus();}
    return;
  }
  cancel_popover_release();
  let mut builder=WebviewWindowBuilder::new(app,"popover",WebviewUrl::App("index.html?popover=1".into())).title("TimeCounter").inner_size(356.0,600.0).min_inner_size(340.0,420.0).max_inner_size(400.0,680.0).decorations(false).resizable(false).skip_taskbar(true).transparent(true).visible(false);
  if std::env::var_os("TIMECOUTER_AUTOTEST").is_some(){builder=builder.visible(false);}
  if let Ok(w)=builder.build(){
    let focus_window=w.clone();
    w.on_window_event(move|event|{if let tauri::WindowEvent::Focused(false)=event{if !POPOVER_PINNED.load(Ordering::SeqCst){hide_popover_now(&focus_window);}}});
    place_popover(&w,app,Some(&rect),Some(cursor));
    let _=w.set_always_on_top(POPOVER_PINNED.load(Ordering::SeqCst));
    if std::env::var_os("TIMECOUTER_AUTOTEST").is_none(){let _=w.show();let _=w.set_focus();}
  }
}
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
#[tauri::command] fn hide_popover(window:tauri::WebviewWindow){let _=window.hide();POPOVER_HIDDEN_AT.store(now_ms(),Ordering::SeqCst);schedule_popover_release(&window);}
#[tauri::command] fn set_popover_pinned(window:tauri::WebviewWindow,pinned:bool){POPOVER_PINNED.store(pinned,Ordering::SeqCst);let _=window.set_always_on_top(pinned);if pinned{cancel_popover_release()}else if !window.is_visible().unwrap_or(false){schedule_popover_release(&window);}}
#[tauri::command] fn popover_pinned()->bool{POPOVER_PINNED.load(Ordering::SeqCst)}
fn tray_image()->tauri::image::Image<'static>{let mut rgba=vec![0u8;32*32*4];for y in 0..32{for x in 0..32{let dx=x as i32-16;let dy=y as i32-16;let disk=dx*dx+dy*dy<220;let hand=(y==16&&x>15&&x<26)||(x==16&&y>7&&y<17);if disk||hand{let i=(y*32+x)*4;let c=if hand{[255,255,255,255]}else{[77,131,197,255]};rgba[i..i+4].copy_from_slice(&c);}}}tauri::image::Image::new_owned(rgba,32,32)}
#[cfg(windows)]#[link(name="user32")]unsafe extern "system"{fn PostMessageW(hwnd:*mut core::ffi::c_void,msg:u32,w:usize,l:isize)->i32;fn EnumWindows(cb:unsafe extern "system" fn(*mut core::ffi::c_void,*mut core::ffi::c_void)->i32,lparam:*mut core::ffi::c_void)->i32;fn GetWindowThreadProcessId(hwnd:*mut core::ffi::c_void,pid:*mut u32)->u32;fn IsWindowVisible(hwnd:*mut core::ffi::c_void)->i32;fn GetWindowTextW(hwnd:*mut core::ffi::c_void,text:*mut u16,max:i32)->i32;}
#[cfg(windows)]
#[link(name="kernel32")]unsafe extern "system"{fn CreateMutexW(attrs:*mut core::ffi::c_void,initial:i32,name:*const u16)->*mut core::ffi::c_void;fn GetLastError()->u32;fn CloseHandle(handle:*mut core::ffi::c_void)->i32;fn CreateEventW(attrs:*mut core::ffi::c_void,manual:i32,initial:i32,name:*const u16)->*mut core::ffi::c_void;fn OpenEventW(access:u32,inherit:i32,name:*const u16)->*mut core::ffi::c_void;fn SetEvent(handle:*mut core::ffi::c_void)->i32;fn WaitForSingleObject(handle:*mut core::ffi::c_void,millis:u32)->u32;}
#[cfg(windows)]
fn visible_timecounter_window()->bool{
  struct Ctx{found:bool}
  unsafe extern "system" fn cb(hwnd:*mut core::ffi::c_void,lparam:*mut core::ffi::c_void)->i32{
    let ctx=&mut *(lparam as *mut Ctx);
    let mut pid=0u32;GetWindowThreadProcessId(hwnd,&mut pid);
    if pid==std::process::id()&&IsWindowVisible(hwnd)!=0{
      let mut text=[0u16;64];let n=GetWindowTextW(hwnd,text.as_mut_ptr(),64);
      if n>0&&String::from_utf16_lossy(&text[..n as usize])=="TimeCounter"{ctx.found=true;return 0}
    }
    1
  }
  let mut ctx=Ctx{found:false};
  unsafe{EnumWindows(cb,&mut ctx as *mut Ctx as *mut core::ffi::c_void);}
  ctx.found
}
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
  let snapshot={{ok:false,fullBytes:0}};
  try{{const s=await window.__TAURI_INTERNALS__.invoke('snapshot',{{}});snapshot={{ok:true,ms:performance.now()-t2,projects:s.projects.length,entries:s.entries.length,tasks:s.tasks.length,usage:s.usage.length,fullBytes:JSON.stringify(s).length}};}}catch(e){{snapshot={{ok:false,error:String(e)}}}}
  let compact={{ok:false}};
  try{{const t3=performance.now();const p=await window.__TAURI_INTERNALS__.invoke('popover_snapshot');compact={{ok:true,ms:performance.now()-t3,bytes:JSON.stringify(p).length,tasks:p.tasks.length,recent:p.recent.length,today:p.today.seconds,week:p.week.seconds,month:p.month.seconds}};}}catch(e){{compact={{ok:false,error:String(e)}}}}
  const nav=performance.getEntriesByType('navigation')[0];
  const payload=JSON.stringify({{ok:ready,startEpoch:started,readyAt:readyAt,readyMs:readyAt-started,action:action,titlebar:titlebar,snapshot:snapshot,compact:compact,domInteractive:nav?nav.domInteractive:null,domContentLoaded:nav?nav.domContentLoadedEventEnd:null,loadEvent:nav?nav.loadEventEnd:null}});
  await window.__TAURI_INTERNALS__.invoke('qa_startup_report',{{payload:payload}});
 }}catch(e){{
  try{{await window.__TAURI_INTERNALS__.invoke('qa_startup_report',{{payload:JSON.stringify({{ok:false,error:String(e),startEpoch:started}})}})}}catch(_){{}}
 }}
}})();
}})();"#)}
fn start_usage_worker(app:tauri::AppHandle){std::thread::spawn(move||{
  std::thread::sleep(StdDuration::from_millis(900));
  loop{
    // The connection lives only for the sweep; between sweeps nothing stays cached.
    if let Ok(mut c)=db(){
      let mut more=true;
      while more{
        match usage_scan_pass_conn(&app,&mut c){Ok((budget_more,_))=>more=budget_more,Err(_)=>more=false}
        if more{std::thread::sleep(StdDuration::from_millis(750));}
      }
    }
    // Five minutes between background log sweeps; opening the panel, changing a
    // linked folder or viewing Reports wakes it immediately through USAGE_SIGNAL.
    wait_signal(&USAGE_SIGNAL,StdDuration::from_secs(300));
  }
});}
fn main(){
 #[cfg(windows)]let mutex=unsafe{let name=instance_name("TimeCounterMain");let h=CreateMutexW(std::ptr::null_mut(),0,name.as_ptr());if h.is_null(){return}if GetLastError()==183{CloseHandle(h);signal_open();return}h};
 #[cfg(windows)]let open_event=unsafe{let n=instance_name("TimeCounterOpen");CreateEventW(std::ptr::null_mut(),0,0,n.as_ptr())};
 #[cfg(windows)]let event_raw=open_event as usize;
 let builder=tauri::Builder::default().plugin(tauri_plugin_dialog::init()).plugin(tauri_plugin_fs::init()).setup(move|app|{
  let open=MenuItem::with_id(app,"open","Open TimeCounter",true,None::<&str>)?;let quit=MenuItem::with_id(app,"quit","Quit",true,None::<&str>)?;let menu=Menu::with_items(app,&[&open,&quit])?;
  let tray=TrayIconBuilder::new().icon(tray_image()).menu(&menu).tooltip("TimeCounter").on_menu_event(|app,e|match e.id().as_ref(){"open"=>show_panel(app),"quit"=>{EXIT_FROM_TRAY.store(true,Ordering::SeqCst);app.exit(0)},_=>{}}).on_tray_icon_event(|tray,e|if let TrayIconEvent::Click{button:MouseButton::Left,button_state:MouseButtonState::Up,rect,position,..}=e{show_popover_at(tray.app_handle(),rect,position)}).build(app)?;
  app.manage(tray);
  show_panel(app.handle());
  #[cfg(all(windows,debug_assertions))]
  if let Some(out)=std::env::var_os("TIMECOUTER_POPOVER_QA").map(PathBuf::from){
    let handle=app.handle().clone();
    std::thread::spawn(move||{
      std::thread::sleep(StdDuration::from_millis(900));
      if let Ok(Some(monitor))=handle.primary_monitor(){
        let work=monitor.work_area();
        let x=(work.position.x+work.size.width as i32-24) as f64;
        let y=(work.position.y+work.size.height as i32) as f64;
        show_popover_at(&handle,Rect{position:Position::Physical(PhysicalPosition::new(x as i32,y as i32)),size:Size::Physical(tauri::PhysicalSize::new(24u32,24u32))},PhysicalPosition::<f64>::new(x+12.0,y+12.0));
        std::thread::sleep(StdDuration::from_millis(650));
        if let Some(popover)=handle.get_webview_window("popover"){
          let position=popover.outer_position().ok().map(|p|(p.x,p.y)).unwrap_or((0,0));
          let size=popover.outer_size().ok().map(|s|(s.width,s.height)).unwrap_or((0,0));
          let json=format!("{{\"work\":[{},{},{},{}],\"scale\":{},\"position\":[{},{}],\"size\":[{},{}],\"visible\":{},\"pinned\":{}}}",work.position.x,work.position.y,work.size.width,work.size.height,monitor.scale_factor(),position.0,position.1,size.0,size.1,popover.is_visible().unwrap_or(false),POPOVER_PINNED.load(Ordering::SeqCst));
          let _=fs::write(&out,json);
        }
      }
      handle.exit(0);
    });
  }

  // Bench hook for scripts/measure-tray.ps1: drives the same hide/reopen path a
  // tray click uses, without a desktop or global input. Inert without the env.
  if let Some(out)=std::env::var_os("TIMECOUTER_TRAY_BENCH").map(PathBuf::from){
    let handle=app.handle().clone();
    std::thread::spawn(move||{
      let write=|phase:&str,extra:&str|{let _=fs::write(&out,format!("{{\"phase\":\"{phase}\",\"at\":{}{extra}}}",now_ms()));};
      let tray=|offset:f64|{
        if let Some(Some(monitor))=handle.primary_monitor().ok(){
          let work=monitor.work_area();
          let x=(work.position.x+work.size.width as i32-24) as f64;
          let y=(work.position.y+work.size.height as i32) as f64;
          show_popover_at(&handle,Rect{position:Position::Physical(PhysicalPosition::new(x as i32,y as i32)),size:Size::Physical(tauri::PhysicalSize::new(24u32,24u32))},PhysicalPosition::<f64>::new(x+12.0,y+offset));
        }
      };
      std::thread::sleep(StdDuration::from_millis(1500));write("open","");
      std::thread::sleep(StdDuration::from_millis(1500));
      tray(12.0);
      std::thread::sleep(StdDuration::from_millis(1000));
      if let Some(popover)=handle.get_webview_window("popover"){hide_popover_now(&popover);}
      std::thread::sleep(StdDuration::from_millis(500));
      if let Some(main)=handle.get_webview_window("main"){
        #[cfg(windows)]unsafe{if let Ok(hwnd)=main.hwnd(){PostMessageW(hwnd.0 as *mut core::ffi::c_void,0x0010,0,0);}}
      }
      write("hidden","");
      let hidden_at=now_ms();let target=hidden_at+28_000;
      std::thread::sleep(StdDuration::from_millis(target.saturating_sub(now_ms())));
      let released=handle.get_webview_window("popover").is_none();
      write("beforeReopen",&format!(",\"releasedBeforeReopen\":{released}"));
      let started=now_ms();
      let main_mode=std::env::var_os("TIMECOUTER_BENCH_MAIN").is_some();
      if main_mode{show_panel(&handle);}else{tray(12.0);}
      let mut shown=0u64;
      #[cfg(windows)]for _ in 0..600{if visible_timecounter_window(){shown=now_ms()-started;break}std::thread::sleep(StdDuration::from_millis(5));}
      let mut visible=false;
      for _ in 0..300{if handle.get_webview_window(if main_mode{"main"}else{"popover"}).and_then(|w|w.is_visible().ok()).unwrap_or(false){visible=true;break}std::thread::sleep(StdDuration::from_millis(10));}
      let ready_ms=now_ms()-started;
      write("reopened",&format!(",\"reopenMs\":{shown},\"reopenReadyMs\":{ready_ms},\"reopenVisible\":{visible},\"releasedBeforeReopen\":{released}"));
    });
  }

  #[cfg(all(windows,debug_assertions))]if let Some(dir)=std::env::var_os("TIMECOUTER_CAPTURE_DIR").map(PathBuf::from){let page=std::env::var("TIMECOUTER_CAPTURE_PAGE").unwrap_or_default();if let Some(w)=app.get_webview_window("main"){if std::env::var_os("TIMECOUTER_CAPTURE_KEYS").is_some(){qa_keyboard_events(w.clone());}let path=dir.join(if page=="popover"{"popover.png"}else if page=="Timeline"{"timeline.png"}else if page=="Reports"{"reports.png"}else if page=="folder-editor"{"folder-editor.png"}else{"tracking.png"});let edit=page=="folder-editor";std::thread::spawn(move||{let delay=if std::env::var_os("TIMECOUTER_CAPTURE_SCROLL_QA").is_some(){20}else{5};std::thread::sleep(StdDuration::from_secs(delay));capture_preview(w,path,edit);});}}
  maintenance_worker();start_usage_worker(app.handle().clone());
  #[cfg(windows)]{let handle=app.handle().clone();std::thread::spawn(move||loop{let result=unsafe{WaitForSingleObject(event_raw as *mut core::ffi::c_void,500)};if result==0{let h=handle.clone();let _=handle.run_on_main_thread(move||show_panel(&h));}});}
  if let Some(ms)=std::env::var("TIMECOUTER_AUTOTEST_EXIT_MS").ok().and_then(|s|s.parse::<u64>().ok()){let handle=app.handle().clone();std::thread::spawn(move||{std::thread::sleep(StdDuration::from_millis(ms));EXIT_FROM_TRAY.store(true,Ordering::SeqCst);handle.exit(0);});}Ok(())
 });
 #[cfg(debug_assertions)]
 let builder=builder.invoke_handler(tauri::generate_handler![snapshot,snapshot_since,database_revision,save_project,delete_project,save_folder,delete_folder,save_task,delete_task,start_timer,stop_timer,add_entry,update_entry,delete_entry,save_setting,export_csv,report,import_timemator,agent_status,agent_setup,heartbeat,open_main_panel,close_popover,hide_popover,set_popover_pinned,popover_pinned,popover_snapshot,qa_startup_report]);
 #[cfg(not(debug_assertions))]
 let builder=builder.invoke_handler(tauri::generate_handler![snapshot,snapshot_since,database_revision,save_project,delete_project,save_folder,delete_folder,save_task,delete_task,start_timer,stop_timer,add_entry,update_entry,delete_entry,save_setting,export_csv,report,import_timemator,agent_status,agent_setup,heartbeat,open_main_panel,close_popover,hide_popover,set_popover_pinned,popover_pinned,popover_snapshot]);
 let application=builder.build(tauri::generate_context!()).expect("TimeCounter failed");
 application.run(|_,event|match event{
  RunEvent::ExitRequested{api,..}=>if !EXIT_FROM_TRAY.load(Ordering::SeqCst){api.prevent_exit()},
  // The persistent WAL is normal during a session; fold it into the main file
  // on a real quit so a copy of timecounter.sqlite3 stays self-contained.
  RunEvent::Exit=>{if let Ok(c)=db(){let _=c.execute_batch("PRAGMA wal_checkpoint(TRUNCATE)");}},
  _=>{}
 });
 #[cfg(windows)]unsafe{CloseHandle(open_event);CloseHandle(mutex);}
}
#[cfg(test)]
mod tests{
 use super::*;
 fn fixture()->Connection{
  let c=Connection::open_in_memory().unwrap();
  c.execute_batch("CREATE TABLE projects(id INTEGER PRIMARY KEY,name TEXT,color TEXT,rate REAL,path TEXT);
   CREATE TABLE tasks(id INTEGER PRIMARY KEY,project_id INTEGER,folder_id INTEGER,name TEXT);
   CREATE TABLE entries(id INTEGER PRIMARY KEY,task_id INTEGER,start TEXT,end TEXT,source TEXT,last_activity TEXT,session TEXT DEFAULT '');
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


#[cfg(test)]
mod popover_tests {
  use super::popover_geometry;
  fn close(a:f64,b:f64)->bool{(a-b).abs()<1.5}
  #[test]
  fn anchors_above_bottom_tray_and_clamps(){
    let(x,y,h)=popover_geometry((0.0,0.0,1920.0,1040.0),1.0,(1850.0,1040.0,20.0,20.0),None);
    assert!(close(x as f64,1514.0)&&close(y as f64,432.0)&&close(h,600.0));
    let(x,_,_)=popover_geometry((0.0,0.0,1920.0,1040.0),1.0,(10.0,1040.0,20.0,20.0),None);
    assert!(close(x as f64,8.0));
  }
  #[test]
  fn anchors_below_top_tray(){
    let(x,y,h)=popover_geometry((0.0,32.0,1920.0,1048.0),1.0,(1850.0,0.0,20.0,20.0),None);
    assert!(close(x as f64,1514.0)&&close(y as f64,40.0)&&close(h,600.0));
  }
  #[test]
  fn anchors_beside_side_trays(){
    let(x,y,_)=popover_geometry((48.0,0.0,1872.0,1080.0),1.0,(0.0,500.0,20.0,20.0),None);
    assert!(close(x as f64,56.0)&&close(y as f64,210.0));
    let(x,y,_)=popover_geometry((0.0,0.0,1872.0,1080.0),1.0,(1872.0,500.0,20.0,20.0),None);
    assert!(close(x as f64,1508.0)&&close(y as f64,210.0));
  }
  #[test]
  fn keeps_second_monitor_offsets(){
    let(x,y,_)=popover_geometry((1920.0,0.0,1920.0,1040.0),1.0,(3770.0,1040.0,20.0,20.0),None);
    assert!(close(x as f64,3434.0)&&close(y as f64,432.0));
  }
  #[test]
  fn scales_for_dpi(){
    let(x,y,h)=popover_geometry((0.0,0.0,2560.0,1400.0),1.5,(2500.0,1400.0,30.0,30.0),None);
    assert!(close(x as f64,1996.0)&&close(y as f64,488.0)&&close(h,600.0));
  }
}

#[cfg(test)]
mod popover_backend_tests {
  use super::*;
  fn fixture()->Connection{
    let c=Connection::open_in_memory().unwrap();
    c.execute_batch("CREATE TABLE projects(id INTEGER PRIMARY KEY,name TEXT,color TEXT,rate REAL,path TEXT);
      CREATE TABLE folders(id INTEGER PRIMARY KEY,project_id INTEGER,name TEXT,color TEXT,rate REAL,billable INTEGER);
      CREATE TABLE tasks(id INTEGER PRIMARY KEY,project_id INTEGER,folder_id INTEGER,name TEXT);
      CREATE TABLE entries(id INTEGER PRIMARY KEY,task_id INTEGER,start TEXT,end TEXT,source TEXT,last_activity TEXT,session TEXT DEFAULT '');
      CREATE TABLE settings(key TEXT PRIMARY KEY,value TEXT NOT NULL);
      INSERT INTO projects VALUES(10,'Studio','blue',60,''),(11,'Lab','red',0,'');
      INSERT INTO folders VALUES(30,10,'Deep','green',120,1),(31,10,'Free','gray',NULL,0);
      INSERT INTO tasks VALUES(20,10,NULL,'General'),(21,10,30,'Deep work'),(22,11,NULL,'Experiment'),(23,10,31,'Unbilled');").unwrap();
    c
  }
  fn at(text:&str)->NaiveDateTime{NaiveDateTime::parse_from_str(text,"%Y-%m-%d %H:%M:%S").unwrap()}
  fn entry(c:&Connection,task:i64,start:&str,end:&str){c.execute("INSERT INTO entries(task_id,start,end,source) VALUES(?,?,?,'manual')",params![task,start,end]).unwrap();}
  fn task(snapshot:&PopoverSnapshot,id:i64)->&Task{snapshot.tasks.iter().find(|task|task.id==id).unwrap()}
  fn legacy_overlap(start:&str,end:Option<&str>,from:&str,to:&str)->i64{
    let Some(a)=dt(start) else{return 0};
    let Some(lo)=dt(from) else{return 0};
    let Some(hi)=dt(to) else{return 0};
    let b=end.and_then(dt).unwrap_or_else(||Local::now().naive_local());
    (b.min(hi)-a.max(lo)).num_seconds().max(0)
  }
  fn legacy_period(entries:&[Entry],from:&str,to:&str)->Totals{
    let mut total=Totals{seconds:0,amount:0.0};
    for e in entries{let seconds=legacy_overlap(&e.start,e.end.as_deref(),from,to);total.seconds+=seconds;total.amount+=seconds as f64*e.rate/3600.0}
    total
  }
  fn legacy_task_totals(c:&Connection,now:NaiveDateTime)->(HashMap<i64,(i64,f64)>,Totals,Totals,Totals,Vec<i64>){
    let bounds=PopoverBounds::at(now);let(from,to)=bounds.range();let(a,b)=(fmt_dt(from),fmt_dt(to));
    let entries=all_entries(c,&a,&b).unwrap();
    let mut totals:HashMap<i64,(i64,f64)>=HashMap::new();
    for e in &entries{let value=totals.entry(e.task_id).or_insert((0,0.0));value.0+=e.seconds;value.1+=e.amount;}
    let mut recent=Vec::new();let mut seen=std::collections::HashSet::new();
    for e in &entries{if seen.insert(e.task_id){recent.push(e.task_id)}if recent.len()==5{break}}
    (totals,legacy_period(&entries,&fmt_dt(bounds.today),&fmt_dt(bounds.today+Duration::days(1))),legacy_period(&entries,&fmt_dt(bounds.week),&fmt_dt(bounds.next_week)),legacy_period(&entries,&fmt_dt(bounds.month),&fmt_dt(bounds.next_month)),recent)
  }
  #[test]
  fn compact_matches_legacy_periods_recent_and_task_totals(){
    let c=fixture();
    let now=at("2026-04-15 12:00:00");
    entry(&c,20,"2026-04-15 09:00:00","2026-04-15 10:00:00");
    entry(&c,20,"2026-04-14 23:30:00","2026-04-15 00:30:00");
    entry(&c,21,"2026-04-02 08:00:00","2026-04-02 09:00:00");
    entry(&c,22,"2026-03-31 23:00:00","2026-04-01 01:00:00");
    entry(&c,23,"2026-04-10 10:00:00","2026-04-10 11:00:00");
    let snapshot=popover_data_at(&c,now).unwrap();
    let(legacy_totals,legacy_today,legacy_week,legacy_month,legacy_recent)=legacy_task_totals(&c,now);
    for task in &snapshot.tasks{let(seconds,amount)=legacy_totals.get(&task.id).copied().unwrap_or((0,0.0));assert_eq!(task.seconds,seconds,"task {}",task.id);assert!((task.amount-amount).abs()<1e-9,"task {}",task.id)}
    for(a,b,label)in[(&snapshot.today,&legacy_today,"today"),(&snapshot.week,&legacy_week,"week"),(&snapshot.month,&legacy_month,"month")]{assert_eq!(a.seconds,b.seconds,"{label}");assert!((a.amount-b.amount).abs()<1e-9,"{label}")}
    assert_eq!(snapshot.recent.iter().map(|task|task.id).collect::<Vec<_>>(),legacy_recent);
    assert_eq!(snapshot.today.seconds,5400);
    assert_eq!(snapshot.week.seconds,7200);
    assert_eq!(snapshot.month.seconds,18000);
    assert!((snapshot.month.amount-240.0).abs()<1e-9);
    assert_eq!(task(&snapshot,20).seconds,7200);
    assert_eq!(task(&snapshot,21).amount,120.0);
    assert_eq!(task(&snapshot,23).amount,0.0);
  }
  #[test]
  fn task_totals_stay_inside_month_when_week_overlaps_previous_month(){
    let c=fixture();
    let now=at("2026-04-01 12:00:00");
    entry(&c,20,"2026-03-30 10:00:00","2026-03-30 11:00:00");
    entry(&c,20,"2026-04-01 09:00:00","2026-04-01 10:00:00");
    let snapshot=popover_data_at(&c,now).unwrap();
    let(legacy_totals,_,_,_,_)=legacy_task_totals(&c,now);
    assert_eq!(task(&snapshot,20).seconds,3600);
    assert_eq!(legacy_totals.get(&20).unwrap().0,7200);
    assert_eq!(snapshot.today.seconds,3600);
    assert_eq!(snapshot.week.seconds,7200);
    assert_eq!(snapshot.month.seconds,3600);
    assert_eq!(snapshot.recent.iter().map(|task|task.id).collect::<Vec<_>>(),vec![20]);
  }
  #[test]
  fn running_entry_uses_the_same_now_and_stays_recent(){
    let c=fixture();
    let now=at("2026-04-15 12:00:00");
    c.execute("INSERT INTO entries(task_id,start,end,source) VALUES(20,'2026-04-15 11:30:00',NULL,'manual')",[]).unwrap();
    let snapshot=popover_data_at(&c,now).unwrap();
    let running=snapshot.running.as_ref().expect("running entry");
    assert_eq!((running.task_id,running.seconds),(20,1800));
    assert_eq!(snapshot.today.seconds,1800);
    assert_eq!(snapshot.week.seconds,1800);
    assert_eq!(snapshot.month.seconds,1800);
    assert_eq!(task(&snapshot,20).seconds,1800);
    assert_eq!(snapshot.recent.first().map(|task|task.id),Some(20));
  }
  #[test]
  fn click_guard_keeps_discard_after_blur_and_reopen_rearms(){
    assert_eq!(popover_click_action(true,0),PopoverClick::Hide);
    assert_eq!(popover_click_action(false,120),PopoverClick::Ignore);
    assert_eq!(popover_click_action(false,POPOVER_REOPEN_GUARD_MS),PopoverClick::Show);
    let armed=7u64;
    assert!(!popover_release_due(1_000,999,armed,armed,false,false));
    assert!(popover_release_due(1_000,1_000,armed,armed,false,false),"quick click after blur must not cancel discard");
    assert!(!popover_release_due(1_000,2_000,armed,armed,false,true),"pinned");
    assert!(!popover_release_due(1_000,2_000,armed,armed,true,false),"visible");
    assert!(!popover_release_due(1_000,2_000,armed,armed+1,false,false),"reopened");
    assert!(popover_release_due(3_000,3_200,armed+1,armed+1,false,false),"hidden again");
    assert!(!popover_release_due(0,9_999,armed+1,armed+1,false,false),"no deadline");
  }
  #[test]
  fn quick_click_after_blur_keeps_release_and_show_cancels_it(){
    POPOVER_EPOCH.store(40,Ordering::SeqCst);POPOVER_RELEASE_EPOCH.store(40,Ordering::SeqCst);POPOVER_RELEASE_AT.store(5_000,Ordering::SeqCst);
    assert_eq!(popover_click_action(false,120),PopoverClick::Ignore);
    assert!(popover_release_due(POPOVER_RELEASE_AT.load(Ordering::SeqCst),5_100,POPOVER_RELEASE_EPOCH.load(Ordering::SeqCst),POPOVER_EPOCH.load(Ordering::SeqCst),false,false));
    cancel_popover_release();
    assert_eq!(POPOVER_RELEASE_AT.load(Ordering::SeqCst),0);
    assert!(!popover_release_due(5_000,5_100,40,POPOVER_EPOCH.load(Ordering::SeqCst),false,false));
    POPOVER_RELEASE_EPOCH.store(POPOVER_EPOCH.load(Ordering::SeqCst),Ordering::SeqCst);POPOVER_RELEASE_AT.store(9_000,Ordering::SeqCst);
    assert!(popover_release_due(9_000,9_200,POPOVER_RELEASE_EPOCH.load(Ordering::SeqCst),POPOVER_EPOCH.load(Ordering::SeqCst),false,false),"hide after reopen re-arms");
  }
  #[test]
  fn change_log_patches_only_touched_entries(){
    let c=Connection::open_in_memory().unwrap();
    schema::ensure(&c).unwrap();
    c.execute_batch("INSERT INTO projects(id,name,rate) VALUES(1,'Work',60);INSERT INTO tasks(id,project_id,name) VALUES(1,1,'Design');").unwrap();
    let start="2026-04-01 00:00:00";let end="2026-05-01 00:00:00";
    assert!(changes_since(&c,0,start,end).unwrap().full);
    let since=change_seq(&c).unwrap();
    c.execute("INSERT INTO entries(id,task_id,start,end,source) VALUES(10,1,'2026-04-10 09:00:00',NULL,'manual')",[]).unwrap();
    let patch=changes_since(&c,since,start,end).unwrap();
    assert!(!patch.full);
    assert_eq!(patch.entries.len(),1);
    assert_eq!(patch.entries[0].id,10);
    assert_eq!(patch.running.as_ref().map(|entry|entry.id),Some(10));
    let since=patch.change_seq;
    c.execute("UPDATE entries SET end='2026-04-10 09:30:00' WHERE id=10",[]).unwrap();
    let patch=changes_since(&c,since,start,end).unwrap();
    assert_eq!(patch.entries[0].end.as_deref(),Some("2026-04-10 09:30:00"));
    assert_eq!(patch.entries[0].seconds,1800);
    assert!(patch.running.is_none());
    let since=patch.change_seq;
    c.execute("UPDATE projects SET name='Renamed' WHERE id=1",[]).unwrap();
    assert!(changes_since(&c,since,start,end).unwrap().full,"hierarchy changes fall back");
    let since=change_seq(&c).unwrap();
    c.execute("DELETE FROM entries WHERE id=10",[]).unwrap();
    let patch=changes_since(&c,since,start,end).unwrap();
    assert!(!patch.full);
    assert_eq!(patch.deleted,vec![10]);
    let since=change_seq(&c).unwrap();
    c.execute("INSERT INTO usage(project_id,provider,model,day) VALUES(1,'Claude','x','2026-04-10')",[]).unwrap();
    let patch=changes_since(&c,since,start,end).unwrap();
    assert!(!patch.full,"usage changes do not force a month reload");
    assert!(patch.usage_changed);
    assert!(patch.entries.is_empty());
    let since=change_seq(&c).unwrap();
    c.execute("INSERT INTO settings(key,value) VALUES('opencode_activity_cursor','1') ON CONFLICT(key) DO UPDATE SET value=excluded.value",[]).unwrap();
    let patch=changes_since(&c,since,start,end).unwrap();
    assert!(!patch.full);
    assert!(!patch.usage_changed,"internal cursor writes stay out of the change log");
    assert!(patch.entries.is_empty());
    assert!(changes_since(&c,1,start,end).unwrap().full,"an early revision falls back");
    assert!(changes_since(&c,change_seq(&c).unwrap()+5,start,end).unwrap().full,"an unknown future revision falls back");
  }
  #[test]
  fn change_patches_cover_concurrent_writes(){
    let dir=std::env::temp_dir().join(format!("tc-changes-{}-{}",std::process::id(),now_ms()));
    fs::create_dir_all(&dir).unwrap();
    let path=dir.join("t.sqlite3");
    let setup=Connection::open(&path).unwrap();
    schema::ensure(&setup).unwrap();
    setup.execute_batch("INSERT INTO projects(id,name,rate) VALUES(1,'W',60);INSERT INTO tasks(id,project_id,name) VALUES(1,1,'Design');").unwrap();
    let since=change_seq(&setup).unwrap();
    drop(setup);
    let writer_path=path.clone();
    let writer=std::thread::spawn(move||{
      let c=Connection::open(writer_path).unwrap();
      c.busy_timeout(StdDuration::from_secs(4)).unwrap();
      for i in 0..80i64{
        let start=format!("2026-04-10 10:{:02}:00",i%60);
        let end=format!("2026-04-10 10:{:02}:30",i%60);
        c.execute("INSERT INTO entries(task_id,start,end,source) VALUES(1,?,?,'manual')",params![start,end]).unwrap();
      }
    });
    let reader=Connection::open(&path).unwrap();
    reader.busy_timeout(StdDuration::from_secs(4)).unwrap();
    let start="2000-01-01 00:00:00";let end="2100-01-01 00:00:00";
    let mut cursor=since;let mut seen=std::collections::HashSet::new();let mut full=false;
    while !writer.is_finished(){
      let patch=changes_since(&reader,cursor,start,end).unwrap();
      if patch.full{full=true;cursor=patch.change_seq;}
      else{for entry in patch.entries{seen.insert(entry.id);}for id in patch.deleted{seen.remove(&id);}cursor=patch.change_seq;}
      std::thread::sleep(StdDuration::from_millis(1));
    }
    writer.join().unwrap();
    let patch=changes_since(&reader,cursor,start,end).unwrap();
    if patch.full{full=true;}else{for entry in patch.entries{seen.insert(entry.id);}for id in patch.deleted{seen.remove(&id);}}
    assert!(!full,"80 changes stay inside the 100-row change window");
    for id in 1..=80{assert!(seen.contains(&id),"patch skipped entry {id}");}
    drop(reader);let _=fs::remove_dir_all(&dir);
  }
  #[test]
  fn compact_backend_release_bench(){
    let c=fixture();let now=at("2026-04-15 12:00:00");
    let month=at("2026-04-01 00:00:00");
    let span=(now-month).num_seconds();
    for i in 0..3000i64{
      let start=month+Duration::seconds(i*7919%span);
      let end=start+Duration::minutes(20+i%45);
      c.execute("INSERT INTO entries(task_id,start,end,source) VALUES(?,?,?,'manual')",params![20+(i%4),fmt_dt(start),fmt_dt(end)]).unwrap();
    }
    for _ in 0..2{let _=popover_data_at(&c,now).unwrap();let _=legacy_task_totals(&c,now);}
    let timed=|f:&mut dyn FnMut()|->f64{let mut best=f64::MAX;for _ in 0..5{let t=std::time::Instant::now();f();best=best.min(t.elapsed().as_secs_f64()*1000.0)}best};
    let mut compact=||{let _=popover_data_at(&c,now).unwrap();};
    let mut legacy=||{let _=legacy_task_totals(&c,now);};
    let compact_ms=timed(&mut compact);let legacy_ms=timed(&mut legacy);
    let snapshot=popover_data_at(&c,now).unwrap();let(_,legacy_today,legacy_week,legacy_month,_)=legacy_task_totals(&c,now);
    assert_eq!((snapshot.today.seconds,snapshot.week.seconds,snapshot.month.seconds),(legacy_today.seconds,legacy_week.seconds,legacy_month.seconds));
    eprintln!("POPOVER_BENCH entries=3000 legacy_best_ms={legacy_ms:.3} compact_best_ms={compact_ms:.3} speedup={:.2}x",legacy_ms/compact_ms);
  }
}

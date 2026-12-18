mod integrations;
mod schema;
use chrono::{Local,TimeZone};
use rusqlite::{params,Connection,OptionalExtension,Transaction};
use serde_json::{json,Value};
use std::{io::{self,BufRead},path::PathBuf};
fn open()->Result<Connection,String>{
    let p=std::env::var_os("APPDATA").map(PathBuf::from).unwrap_or_else(std::env::temp_dir).join("TimeCounter");
    std::fs::create_dir_all(&p).map_err(|e|e.to_string())?;
    let c=Connection::open(p.join("timecounter.sqlite3")).map_err(|e|e.to_string())?;
    c.busy_timeout(std::time::Duration::from_secs(4)).map_err(|e|e.to_string())?;
    // journal_mode is persistent: the schema step sets it only when the database
    // is created. User-facing commits keep the original durability: WAL with
    // synchronous=FULL, so a returned "Counting …" is durable against power loss.
    c.pragma_update(None,"foreign_keys","ON").map_err(|e|e.to_string())?;
    // SQLite's connection default is synchronous=FULL, which is the durability
    // level this CLI needs. Setting it explicitly forced extra WAL I/O on every
    // one-shot process, so keep the default and assert it in the tests.
    schema::ensure(&c)?;
    schema::persist_wal(&c);
    Ok(c)
}
fn open_read()->Result<Connection,String>{
    let p=std::env::var_os("APPDATA").map(PathBuf::from).unwrap_or_else(std::env::temp_dir).join("TimeCounter");
    let path=p.join("timecounter.sqlite3");
    if let Ok(c)=Connection::open_with_flags(&path,rusqlite::OpenFlags::SQLITE_OPEN_READ_ONLY){
        c.busy_timeout(std::time::Duration::from_secs(4)).map_err(|e|e.to_string())?;
        // Touch a page that lives in the WAL too: a read-only connection must be
        // able to recover/see it, otherwise fall back to the writable opener.
        if schema::ready(&c)&&c.query_row("SELECT 1 FROM settings LIMIT 1",[],|r|r.get::<_,i64>(0)).is_ok(){return Ok(c)}
    }
    open()
}
fn stamp()->String{Local::now().format("%Y-%m-%d %H:%M:%S").to_string()}
fn status(c:&Connection)->Result<String,String>{let row=c.query_row("SELECT p.name,t.name,e.start FROM entries e JOIN tasks t ON t.id=e.task_id JOIN projects p ON p.id=t.project_id WHERE e.end IS NULL",[],|r|Ok((r.get::<_,String>(0)?,r.get::<_,String>(1)?,r.get::<_,String>(2)?))).optional().map_err(|e|e.to_string())?;Ok(row.map(|(p,t,s)|format!("Counting {t} in {p} since {s}")).unwrap_or("Nothing is counting".into()))}
fn start(c:&Connection,task:&str,project:&str,source:&str)->Result<String,String>{let tx=Transaction::new_unchecked(c,rusqlite::TransactionBehavior::Immediate).map_err(|e|e.to_string())?;

 let c=&tx;
 if source!="manual"{
    let owner=c.query_row("SELECT source FROM entries WHERE end IS NULL",[],|r|r.get::<_,String>(0)).optional().map_err(|e|e.to_string())?;
    if owner.as_ref().is_some_and(|s|s!=source){return Err("Another timer is active. Stop it in TimeCounter first.".into())}
    if owner.is_none(){c.execute("DELETE FROM settings WHERE key='active_agent_session'",[]).map_err(|e|e.to_string())?;}
 }
 let pid=c.query_row("SELECT id FROM projects WHERE name=? COLLATE NOCASE",[project],|r|r.get::<_,i64>(0)).optional().map_err(|e|e.to_string())?.ok_or_else(||format!("Project '{project}' not found"))?;let id=match c.query_row("SELECT id FROM tasks WHERE project_id=? AND name=? COLLATE NOCASE",params![pid,task],|r|r.get::<_,i64>(0)).optional().map_err(|e|e.to_string())?{Some(i)=>i,None=>{c.execute("INSERT INTO tasks(project_id,name) VALUES(?,?)",params![pid,task]).map_err(|e|e.to_string())?;c.last_insert_rowid()}};let n=stamp();c.execute("UPDATE entries SET end=MAX(start,?) WHERE end IS NULL",[&n]).map_err(|e|e.to_string())?;c.execute("INSERT INTO entries(task_id,start,end,source,last_activity) VALUES(?,?,NULL,?,?)",params![id,n,source,n]).map_err(|e|e.to_string())?;
 let result=status(c)?;tx.commit().map_err(|e|e.to_string())?;Ok(result)}
fn stop(c:&Connection)->Result<String,String>{c.execute("UPDATE entries SET end=MAX(start,?) WHERE end IS NULL",[stamp()]).map_err(|e|e.to_string())?;Ok("Timer stopped".into())}
fn projects(c:&Connection)->Result<String,String>{let mut q=c.prepare("SELECT p.name,COALESCE(group_concat(t.name,', '),'') FROM projects p LEFT JOIN tasks t ON t.project_id=p.id GROUP BY p.id ORDER BY p.name").map_err(|e|e.to_string())?;let rows=q.query_map([],|r|Ok(format!("{}: {}",r.get::<_,String>(0)?,r.get::<_,String>(1)?))).map_err(|e|e.to_string())?.collect::<Result<Vec<_>,_>>().map_err(|e|e.to_string())?;Ok(if rows.is_empty(){"No projects yet".into()}else{rows.join("\n")})}
fn usage_report(c:&Connection)->Result<String,String>{let mut q=c.prepare("SELECT provider,model,SUM(input),SUM(output),SUM(cached) FROM usage GROUP BY provider,model ORDER BY provider,model").map_err(|e|e.to_string())?;let rows=q.query_map([],|r|Ok(format!("{} {}: {} input, {} output, {} cached",r.get::<_,String>(0)?,r.get::<_,String>(1)?,r.get::<_,i64>(2)?,r.get::<_,i64>(3)?,r.get::<_,i64>(4)?))).map_err(|e|e.to_string())?.collect::<Result<Vec<_>,_>>().map_err(|e|e.to_string())?;Ok(if rows.is_empty(){"No usage recorded".into()}else{rows.join("\n")})}
fn import_tm(path:&str)->Result<usize,String>{if !std::path::Path::new(path).exists(){return Err(format!("Database not found: {path}"))}let source=Connection::open(path).map_err(|e|e.to_string())?;let mut q=source.prepare("WITH RECURSIVE up(task,node,parent) AS (SELECT Z_PK,Z_PK,ZPARENT FROM ZNODE UNION ALL SELECT up.task,n.Z_PK,n.ZPARENT FROM up JOIN ZNODE n ON n.Z_PK=up.parent) SELECT coalesce(root.ZNAME,''),coalesce(t.ZNAME,''),CASE WHEN t.ZPARENT<>root.Z_PK THEN parent.ZNAME END,s.ZBEGIN+978307200,s.ZEND+978307200,CASE WHEN root.ZHOURLYRATEISSET=1 THEN root.ZHOURLYRATE END FROM ZSESSION s JOIN ZNODE t ON t.Z_PK=s.ZTASK JOIN up ON up.task=t.Z_PK AND up.parent IS NULL JOIN ZNODE root ON root.Z_PK=up.node LEFT JOIN ZNODE parent ON parent.Z_PK=t.ZPARENT WHERE s.ZEND IS NOT NULL ORDER BY s.ZBEGIN").map_err(|e|format!("Unsupported Timemator database: {e}"))?;let rows=q.query_map([],|r|Ok((r.get::<_,String>(0)?,r.get::<_,String>(1)?,r.get::<_,Option<String>>(2)?,r.get::<_,f64>(3)?,r.get::<_,f64>(4)?,r.get::<_,Option<f64>>(5)?))).map_err(|e|e.to_string())?.collect::<Result<Vec<_>,_>>().map_err(|e|e.to_string())?;let mut c=open()?;let tx=c.transaction().map_err(|e|e.to_string())?;let mut count=0;for(project,task,folder,start,end,rate)in rows{let pid=ensure_project(&tx,&project,rate.unwrap_or(0.0))?;let fid=if let Some(f)=folder{Some(ensure_folder(&tx,pid,&f)?)}else{None};let tid=ensure_task(&tx,pid,fid,&task)?;let a=Local.timestamp_opt(start as i64,0).single().map(|x|x.naive_local().format("%Y-%m-%d %H:%M:%S").to_string()).unwrap_or_default();let b=Local.timestamp_opt(end as i64,0).single().map(|x|x.naive_local().format("%Y-%m-%d %H:%M:%S").to_string()).unwrap_or_default();let exists:bool=tx.query_row("SELECT EXISTS(SELECT 1 FROM entries WHERE task_id=? AND abs((julianday(start)-julianday(?))*86400)<1)",params![tid,a],|r|r.get(0)).unwrap_or(false);if !exists&&b>a{tx.execute("INSERT INTO entries(task_id,start,end) VALUES(?,?,?)",params![tid,a,b]).map_err(|e|e.to_string())?;count+=1}}tx.commit().map_err(|e|e.to_string())?;Ok(count)}
fn ensure_project(tx:&Transaction<'_>,name:&str,rate:f64)->Result<i64,String>{if let Some(id)=tx.query_row("SELECT id FROM projects WHERE name=? COLLATE NOCASE",[name],|r|r.get(0)).optional().map_err(|e|e.to_string())?{return Ok(id)}tx.execute("INSERT INTO projects(name,rate) VALUES(?,?)",params![name,rate]).map_err(|e|e.to_string())?;Ok(tx.last_insert_rowid())}
fn ensure_folder(tx:&Transaction<'_>,pid:i64,name:&str)->Result<i64,String>{if let Some(id)=tx.query_row("SELECT id FROM folders WHERE project_id=? AND name=? COLLATE NOCASE",params![pid,name],|r|r.get(0)).optional().map_err(|e|e.to_string())?{return Ok(id)}tx.execute("INSERT INTO folders(project_id,name) VALUES(?,?)",params![pid,name]).map_err(|e|e.to_string())?;Ok(tx.last_insert_rowid())}
fn ensure_task(tx:&Transaction<'_>,pid:i64,fid:Option<i64>,name:&str)->Result<i64,String>{if let Some(id)=tx.query_row("SELECT id FROM tasks WHERE project_id=? AND folder_id IS ? AND name=? COLLATE NOCASE",params![pid,fid,name],|r|r.get(0)).optional().map_err(|e|e.to_string())?{return Ok(id)}tx.execute("INSERT INTO tasks(project_id,folder_id,name) VALUES(?,?,?)",params![pid,fid,name]).map_err(|e|e.to_string())?;Ok(tx.last_insert_rowid())}
fn normalize_path(p:&str)->String{p.trim_end_matches(['\\','/']).replace('/',"\\").to_lowercase()}
fn hook(c:&Connection,v:&Value,agent:&str)->Result<String,String>{
    let cwd=normalize_path(v["cwd"].as_str().unwrap_or(""));
    if cwd.is_empty(){return Ok(String::new())}
    let event=v["hook_event_name"].as_str().or_else(||v["event_name"].as_str()).unwrap_or("UserPromptSubmit");
    let session=v["session_id"].as_str().unwrap_or("");
    let tx=c.unchecked_transaction().map_err(|e|e.to_string())?;
    let mut q=tx.prepare("SELECT id,path FROM projects WHERE path<>''").map_err(|e|e.to_string())?;
    let rows=q.query_map([],|r|Ok((r.get::<_,i64>(0)?,normalize_path(&r.get::<_,String>(1)?)))).map_err(|e|e.to_string())?;
    let Some((pid,_))=rows.filter_map(Result::ok).filter(|(_,root)|cwd==*root||cwd.strip_prefix(root).is_some_and(|s|s.starts_with('\\'))).max_by_key(|(_,root)|root.len()) else{return Ok(String::new())};
    drop(q);
    let n=stamp();
    let current=tx.query_row("SELECT e.id,e.source,t.project_id FROM entries e JOIN tasks t ON t.id=e.task_id WHERE e.end IS NULL",[],|r|Ok((r.get::<_,i64>(0)?,r.get::<_,String>(1)?,r.get::<_,i64>(2)?))).optional().map_err(|e|e.to_string())?;
    if let Some((id,source,owner))=current{
        let linked:String=tx.query_row("SELECT value FROM settings WHERE key='active_agent_session'",[],|r|r.get(0)).unwrap_or_default();
        if source!=agent||owner!=pid||(!linked.is_empty()&&linked!=session){return Ok(String::new())}
        let sql=if event=="Stop"{"UPDATE entries SET end=MAX(start,?) WHERE id=?"}else{"UPDATE entries SET last_activity=? WHERE id=?"};
        tx.execute(sql,params![n,id]).map_err(|e|e.to_string())?;
    }else if matches!(event,"UserPromptSubmit"|"PreToolUse"|"PostToolUse"){
        let task=ensure_task(&tx,pid,None,"General")?;
        tx.execute("INSERT INTO entries(task_id,start,source,last_activity) VALUES(?,?,?,?)",params![task,n,agent,n]).map_err(|e|e.to_string())?;
        tx.execute("INSERT OR REPLACE INTO settings(key,value) VALUES('active_agent_session',?)",[session]).map_err(|e|e.to_string())?;
    }
    tx.commit().map_err(|e|e.to_string())?;
    Ok(String::new())
}
fn handle(c:&Connection,tool:&str,a:&Value,agent:&str)->Result<String,String>{match tool{"timer_status"=>status(c),"stop_timer"=>{
    let changed=c.execute("UPDATE entries SET end=MAX(start,?) WHERE end IS NULL AND source=?",params![stamp(),agent]).map_err(|e|e.to_string())?;
    if changed==0{status(c)}else{Ok("Timer stopped".into())}
},"list_projects"=>projects(c),"report_usage"=>usage_report(c),"start_task"=>start(c,a["task"].as_str().unwrap_or("General"),a["project"].as_str().unwrap_or(""),agent),_=>Err(format!("Unknown command: {tool}"))}}
fn mcp(c:&Connection,agent:&str){for line in io::stdin().lock().lines().map_while(Result::ok){let Ok(v)=serde_json::from_str::<Value>(&line)else{continue};let Some(id)=v.get("id")else{continue};let method=v["method"].as_str().unwrap_or("");let result=match method{"initialize"=>json!({"protocolVersion":v["params"]["protocolVersion"].as_str().unwrap_or("2025-06-18"),"capabilities":{"tools":{}},"serverInfo":{"name":"timecounter","version":"0.1.0"}}),"ping"=>json!({}),"tools/list"=>json!({"tools":[{"name":"timer_status","description":"Shows the running timer","inputSchema":{"type":"object","properties":{}}},{"name":"start_task","description":"Starts a task timer","inputSchema":{"type":"object","properties":{"task":{"type":"string"},"project":{"type":"string"}},"required":["task","project"]}},{"name":"stop_timer","description":"Stops the timer","inputSchema":{"type":"object","properties":{}}},{"name":"list_projects","description":"Lists projects and tasks","inputSchema":{"type":"object","properties":{}}},{"name":"report_usage","description":"Shows AI token usage","inputSchema":{"type":"object","properties":{}}}]}),"tools/call"=>{let name=v["params"]["name"].as_str().unwrap_or("");let a=&v["params"]["arguments"];match handle(c,name,a,agent){Ok(s)=>json!({"content":[{"type":"text","text":s}]}),Err(e)=>json!({"isError":true,"content":[{"type":"text","text":e}]})}},_=>{println!("{}",json!({"jsonrpc":"2.0","id":id,"error":{"code":-32601,"message":"Method not found"}}));continue}};println!("{}",json!({"jsonrpc":"2.0","id":id,"result":result}));}}
fn main(){let args:Vec<String>=std::env::args().skip(1).collect();let agent=args.get(1).map(String::as_str).unwrap_or("claude");
 if matches!(args.first().map(String::as_str),Some("hook"|"mcp"|"setup"))&&!integrations::AGENTS.contains(&agent){eprintln!("Choose claude, codex or opencode");std::process::exit(1)}
 // These commands never touch the database; do not open (or create) it for them.
 match args.first().map(String::as_str){Some("agents")=>{emit(Ok(integrations::status().join(", ")));return}Some("setup")=>{emit(integrations::setup(agent));return}None=>{emit(Ok("Usage: timecounter status | project add <name> | start <task> -p <project> | stop | projects | usage | agents | setup [claude|codex|opencode] | import-timemator <path> | hook | mcp".into()));return}_=>{}}
 let first=args.first().map(String::as_str);
 let read_only=matches!(first,Some("status"|"projects"|"usage"));
 let c=match if read_only{open_read()}else{open()}{Ok(c)=>c,Err(e)=>{eprintln!("{e}");std::process::exit(1)}};
 let out=match args.first().map(String::as_str){Some("status")=>status(&c),Some("stop")=>stop(&c),Some("projects")=>projects(&c),Some("usage")=>usage_report(&c),Some("import-timemator")=>args.get(1).map(|p|import_tm(p).map(|n|format!("Imported {n} entries"))).unwrap_or_else(||Err("Usage: import-timemator <database path>".into())),Some("project") if args.get(1).map(String::as_str)==Some("add")=>{let name=args.iter().skip(2).cloned().collect::<Vec<_>>().join(" ");if name.trim().is_empty(){Err("Say a project name".into())}else{c.execute("INSERT INTO projects(name) VALUES(?)",[name.trim()]).map(|_|format!("Created project {}",name.trim())).map_err(|e|e.to_string())}},Some("start")=>{let mut project=None;let mut rest=Vec::new();let mut i=1;while i<args.len(){if (args[i]=="-p"||args[i]=="--project")&&i+1<args.len(){project=Some(args[i+1].clone());i+=2}else{rest.push(args[i].clone());i+=1}};let cwd=std::env::current_dir().ok().map(|p|p.to_string_lossy().to_string()).unwrap_or_default();let proj=project.unwrap_or_else(||c.query_row("SELECT name FROM projects WHERE path<>'' AND ? LIKE path||'%' ORDER BY length(path) DESC LIMIT 1",[cwd],|r|r.get(0)).unwrap_or_default());start(&c,&rest.join(" "),&proj,"manual")},Some("mcp")=>{mcp(&c,agent);return},Some("hook")=>{let mut body=String::new();let _=std::io::Read::read_to_string(&mut io::stdin(),&mut body);match serde_json::from_str::<Value>(&body){Ok(v)=>hook(&c,&v,agent),Err(e)=>Err(format!("Invalid hook input: {e}"))}},_=>Ok("Usage: timecounter status | project add <name> | start <task> -p <project> | stop | projects | usage | agents | setup [claude|codex|opencode] | import-timemator <path> | hook | mcp".into())};emit(out)}
fn emit(out:Result<String,String>){match out{Ok(s)=>if !s.is_empty(){println!("{s}")},Err(e)=>{eprintln!("{e}");std::process::exit(1)}}}

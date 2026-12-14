export type Task = { id:number; project_id:number; folder_id:number|null; name:string; project:string; color:string; folder?:string; running:boolean; source:string; seconds:number; rate:number; amount:number };
export type Project = { id:number; name:string; color:string; rate:number; path:string; seconds:number; amount:number; folders:Folder[]; tasks:Task[] };
export type Folder = { id:number; project_id:number; name:string; color?:string|null; rate?:number|null; billable:boolean; seconds:number; amount:number; tasks:Task[] };
export type Entry = { id:number; task_id:number; task:string; project:string; color:string; folder?:string; start:string; end?:string|null; seconds:number; rate:number; amount:number; source:string };
export type Usage = { project:string; provider:string; model:string; input:number; output:number; cached:number; total:number };
export type Settings = { theme:string; currency:string; language:string; idle_minutes:number; zoom:number; contrast:boolean; reduce_transparency:boolean; opencode_timer:boolean };
export type Snapshot = { projects:Project[]; tasks:Task[]; entries:Entry[]; usage:Usage[]; running?:Entry|null; start:string; end:string; settings:Settings };

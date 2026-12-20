# TimeCounter for Windows

Track time from the system tray on **Windows 10 or 11 (x64)**. The app uses the [Microsoft Edge WebView2 Runtime](https://developer.microsoft.com/microsoft-edge/webview2/#download).

## Run the portable app

1. [Download the portable ZIP for Windows x64](https://github.com/igorfelipeduca/timecounter/releases/download/windows-v0.1.0/TimeCounter-portable.zip).
2. Right-click `TimeCounter-portable.zip` and select **Extract All**.
3. Open **`TimeCounter.exe`** from the extracted folder. Keep both executables together.

The app runs without an installer. Node.js, npm and Rust are only needed to [build from source](#build-from-source). The executables are unsigned, so the first time Windows shows "Windows protected your PC": click **More info › Run anyway**.

| File | What it does |
|---|---|
| `TimeCounter.exe` | Opens the desktop app and adds the timer to the system tray. |
| `TimeCounterCLI.exe` | Lets you use the command line, connect agents and run the MCP server. Keep it beside the app. |

Click the tray icon to search tasks, restart a timer or see your totals. Closing the window keeps the timer running. Choose **Quit** from the tray menu to exit.

- **Space** starts the selected task or pauses the running timer.
- **Ctrl+=** and **Ctrl+-** change the text size. **Ctrl+0** resets it.
- **Settings** lets you choose a language, currency and theme.

Your data lives in `%APPDATA%\TimeCounter\timecounter.sqlite3`. To update, quit TimeCounter and replace both executables in the same folder.

## AI agents

Edit a project and choose its folder. TimeCounter reads usage locally for that folder and its subfolders. It uses Claude Code and Codex session logs and opens the OpenCode database in read-only mode. Reports group usage by project, agent and model.

For timer controls, open **Settings › AI Agents** and choose **Connect** beside an agent. Restart the agent, then approve the hooks you want to run. You can also run the matching command in PowerShell from the extracted folder.

| Agent | Command | Timer controls |
|---|---|---|
| Claude Code | `.\TimeCounterCLI.exe setup claude` | Prompt and tool hooks, Stop hook and MCP |
| Codex | `.\TimeCounterCLI.exe setup codex` | Prompt and tool hooks, Stop hook and MCP |
| OpenCode | `.\TimeCounterCLI.exe setup opencode` | MCP and skill; optional automatic timer for linked folders |

Run `.\TimeCounterCLI.exe agents` to list configured agents. This checks the files on disk. To test the live connection, ask the agent to show the running timer. Reconfigure after moving the executables.

### What setup changes

Paths below are relative to your user profile. Setup keeps a `.timecounter-backup` copy of each original file it changes.

- **Claude Code** uses `.claude/settings.json` for hooks and `.claude.json` for MCP. The original `setup` command still selects Claude Code.
- **Codex** uses `.codex/hooks.json` and `.codex/config.toml`. Check the server with `codex mcp get timecounter`. Custom `CODEX_HOME` locations are supported.
- **OpenCode** uses `.config/opencode/opencode.json` and `.config/opencode/skills/timecounter/SKILL.md`. Setup writes the OpenCode 2 MCP format at `mcp.servers.timecounter` and leaves existing `mcp.<name>` and legacy server maps untouched; a personal `opencode.jsonc` keeps loading alongside it. Usage comes from `.local/share/opencode/opencode.db`. Setup never starts a timer. On OpenCode 2.2.5, `opencode mcp list --standalone` and `opencode plugin list --standalone --builtin` can print "No MCP servers configured" or "No plugins found" because the private server answers before bootstrap finishes. To check the live connection, start `opencode service start` and run `opencode mcp list`, or look for `mcp connected … tools=5` in the OpenCode log. The TimeCounter skill and MCP tools remain available.

**Optional OpenCode auto timer.** In **Settings › Preferences**, enable **OpenCode auto timer**. While OpenCode messages appear in a linked project folder, TimeCounter keeps an `opencode` timer on that project and refreshes its last activity from the read-only OpenCode database. The timer pauses after **Idle** minutes. A manual timer or a Claude Code/Codex timer always keeps priority and is never interrupted; disabling the option stops only future automatic updates. OpenCode hooks and approvals are not changed.

### MCP tools

The server starts with `TimeCounterCLI.exe mcp <agent>` (claude, codex or opencode) and communicates over standard input and output.

| Tool | What it does |
|---|---|
| `timer_status` | Show the running task. |
| `list_projects` | List projects and tasks. |
| `start_task` | Start a task with a task name and an existing project name. |
| `stop_timer` | Stop the timer owned by that agent. |
| `report_usage` | Show recorded token totals by provider and model. |

## Command line

From the extracted folder, try a short session in PowerShell.

```powershell
.\TimeCounterCLI.exe project add "Studio"
.\TimeCounterCLI.exe start "Design review" -p "Studio"
.\TimeCounterCLI.exe status
.\TimeCounterCLI.exe stop
```

### Parallel timers and history (0.2.0)

A manual timer and separate Claude Code sessions can run together, even on the same task. Open the tray to stop one entry by its number. Reports show elapsed clock time and parallel hours per project. The CSV includes parallel hours for each entry. If two tasks run for the same hour, both keep their full hour and the elapsed time is one hour.

The CLI and MCP server read `CLAUDE_CODE_SESSION_ID`. Hooks use the event’s session ID first. A hook joins manual work in the same project instead of starting a duplicate. After the last activity, the idle limit closes the session at that activity. Use `stop` to end it immediately.

```powershell
.\TimeCounterCLI.exe entries -p "Work" -n 5
.\TimeCounterCLI.exe add "Review" -p "Work" --start "2026-12-14 14:30" --end 15:00
.\TimeCounterCLI.exe edit 262 --end now
.\TimeCounterCLI.exe delete 262
```

Replace 262 with the number from `entries`. Times accept `now`, local clock times, local dates with times and ISO 8601. An edit preserves a running entry unless you supply an end time. Before upgrading, quit the tray app and back up `%APPDATA%\TimeCounter`. Keep the two executables from the same release together.

Use `projects` to list projects, `usage` to view token totals and `import-timemator "C:\path\to\database.sqlite"` to import completed entries.

For OpenCode or another agent with shell access, use the full path so the command works from the project directory. For example, if you extracted the ZIP to `C:\Tools\TimeCounter`, the agent can check the timer with this PowerShell command.

```powershell
& "C:\Tools\TimeCounter\TimeCounterCLI.exe" status
```

## Build from source

**For developers only.** Install Node.js with npm, Rust with the MSVC toolchain, Visual Studio C++ Build Tools and WebView2. From a checkout of this repository, run these commands in PowerShell at the repository root.

```powershell
cd windows
npm ci
npm run build
cargo build --release --locked --bins
.\scripts\package-portable.ps1
```

The packaging script writes `windows\release\TimeCounter-portable.zip` relative to the repository root. To run the local build directly, open `windows\target\release\TimeCounter.exe`.

See the [project README](../README.md) for the macOS version.

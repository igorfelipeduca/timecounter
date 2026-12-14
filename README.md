<p align="center">
  <img src="docs/screenshots/icon.png" width="128" height="128" alt="TimeCounter icon">
</p>

<h1 align="center">TimeCounter</h1>

<p align="center">
  A native time tracker for freelancers that lives in the menu bar on macOS<br>
  and in the notification area on Windows, starting by itself when you work with Claude Code.
</p>

<p align="center">
  <a href="../../releases/latest"><b>Download the latest release</b></a>
  ·
  macOS 26 or later
  ·
  Free and open source (MIT)
</p>

<p align="center">
  <img src="docs/screenshots/tracking.png" alt="Tracking window with projects, folders, tasks and the day's entries">
</p>

## What it does

- **Menu bar timer.** The clock is always visible, and the app lives there, with no Dock icon. Open it to see what's running, search tasks, restart a recent one, check today's, this week's and this month's totals, or open the main window.
- **One month at a time.** The tracking window shows a month: ‹ and › move between months, and every total in the tree and the entries list is for that month. Tasks stay in their project, so there's no need for a folder per month.
- **Projects › folders › tasks.** Each project has an hourly rate. Folders are optional, for sprints or anything else, and can override the rate and the colour or be marked non-billable.
- **Money as you go.** Every entry shows what it's worth, and every day, week and project shows its total.
- **Timeline.** A week calendar of everything you tracked, with the running entry drawn live.
- **Reports.** Day, week, month, year or a custom range, as a chart plus a breakdown by project, folder and task. Export to CSV or PDF.
- **Claude Code integration.** Hooks start the timer when you send a prompt and stop it after a few idle minutes. An MCP server lets Claude name the task it's working on, so entries come out labelled.
- **AI usage per project.** TimeCounter reads the tokens Claude Code and Codex spend from their session logs and adds them up per project, day and model. Other agents, like Cursor, report theirs with `timecounter usage`. Reports show each AI with its models and tokens for the period.
- **A skill for your agents.** Setup writes a `timecounter` skill into the global skills folder of Claude Code, Codex and Cursor, so any of them knows how to start and stop the timer and report its tokens.
- **Text size.** ⌘+ and ⌘− scale the window and the menu bar popover, ⌘0 resets.
- **Light and dark**, accent colour, increased contrast and reduced transparency all follow the system.
- **English, Portuguese and Spanish.** English by default; pick another language in Settings and the app reopens in it. Dates and numbers follow your Mac's region.
- **Any currency.** Amounts start in your region's currency and can be switched in Settings to another one, like dollars, euros or reais. Switching relabels amounts without converting them.

<p align="center">
  <img src="docs/screenshots/menu-bar.png" width="300" alt="Menu bar popover in light mode">
  &nbsp;
  <img src="docs/screenshots/menu-bar-dark.png" width="300" alt="Menu bar popover in dark mode">
</p>

<p align="center">
  <img src="docs/screenshots/timeline.png" alt="Week timeline">
</p>

<p align="center">
  <img src="docs/screenshots/reports.png" alt="Weekly report with a chart, the AI usage card and the task breakdown">
</p>

<p align="center">
  <img src="docs/screenshots/folder-editor.png" width="340" alt="Folder editor with name, project, colour, billing and hourly rate">
</p>

## Install

1. Download `TimeCounter.dmg` from the [latest release](../../releases/latest).
2. Open it and drag **TimeCounter** to **Applications**.
3. Open TimeCounter. The clock shows up in the menu bar.

The app is signed and notarized by Apple, so it opens without warnings.

## Windows

The Windows app lives in [`windows/`](windows/) and is built from source. It uses Rust, Tauri 2, Svelte and SQLite, and keeps the timer in the notification area.

You need Windows 10 or 11 (x64) with the WebView2 Runtime, Rust with the MSVC toolchain, Node.js, and the Visual Studio C++ build tools.

```powershell
cd windows
npm install
npm run build
cargo build --release --bins
.\scripts\package-portable.ps1
```

The script writes `release\TimeCounter-portable.zip`. Extract it and run `TimeCounter.exe`; `TimeCounterCLI.exe` sits next to it. Nothing else needs to be installed.

Click the notification-area icon to open the panel. Closing the panel keeps the timer running, and **Quit** in the tray menu exits the app. **Ctrl+=** and **Ctrl+-** zoom the interface between 80% and 150%, **Ctrl+0** resets it, and **Space** starts the selected task or pauses the running one. Theme, language, currency, idle time and contrast are in **Settings**.

Data lives in `%APPDATA%\TimeCounter\timecounter.sqlite3`. The command line has `status`, `project add <name>`, `start <task> -p <project>`, `stop`, `projects`, `usage`, `import-timemator <path>`, `setup`, `hook` and `mcp`; `setup` adds the Claude Code hooks and MCP server and keeps a `.timecounter-backup` copy of the files it changes.

## Connect it to your AI agents

In **Settings › AI Agents**, click **Install Command and Connect to Agents**, or run this once in a terminal:

```sh
/Applications/TimeCounter.app/Contents/Helpers/timecounter setup
```

Setup does four things:

- links the `timecounter` command into `~/.local/bin`;
- adds hooks to `~/.claude/settings.json` for prompt submit, tool use and stop, keeping the hooks you already have;
- registers the MCP server with `claude mcp add --scope user timecounter`;
- writes the `timecounter` skill to `skills/timecounter/SKILL.md` inside `~/.claude`, `~/.codex` and `~/.cursor`, for each agent installed. The app rewrites it when a new version changes it.

After that, sending a prompt in a project folder starts the timer for the project whose folder matches, and the entry ends at the last activity once the session has been quiet for the idle limit (10 minutes by default, adjustable in Settings).

### AI usage

Every two minutes the app reads what's new in `~/.claude/projects` (Claude Code) and `~/.codex/sessions` (Codex) and adds each reply's tokens to the project whose folder the session ran in. Sessions in folders that aren't linked to a project are skipped. Nothing leaves your Mac.

Agents that don't keep a log on disk can report their own usage, from the project's folder:

```sh
timecounter usage --provider Cursor --model gpt-5 --input 12000 --output 3400
```

`--tokens <n>` takes a single total, and with no numbers at all the agent is still recorded as having worked on the project. The MCP server has the same command as the `report_usage` tool.

## Command line

```text
timecounter status                         what's running now
timecounter start <task> [-p <project>]    start counting (without -p the project comes from the current folder)
timecounter stop                           stop counting
timecounter projects                       list projects, folders and tasks
timecounter usage --provider <ai> [...]    record the tokens an AI spent on the project (see AI usage above)
timecounter import-timemator [file]        import entries from Timemator (running it again doesn't duplicate)
timecounter hook                           receives Claude Code hook events on stdin
timecounter mcp                            MCP server over stdio
timecounter setup                          install the command, connect hooks and MCP, and install the skill
```

### Coming from Timemator

`timecounter import-timemator` reads the finished sessions from a Timemator database and brings them in as TimeCounter entries. Each task's top-level folder becomes a project. By default it looks for the Setapp edition's database; pass a path to read another one. It works on a copy, so Timemator's own files are never written to.

## Your data

Everything is stored on your Mac, in `~/Library/Application Support/TimeCounter`. There is no account, no server and no analytics.

## Build from source

You need Xcode 26 or later and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
git clone https://github.com/igorfelipeduca/timecounter.git
cd timecounter
xcodegen generate
open TimeCounter.xcodeproj
```

Set your own team in **Signing & Capabilities** before running. To build without a team, from the terminal:

```sh
xcodebuild -project TimeCounter.xcodeproj -scheme TimeCounter -configuration Release \
  -derivedDataPath build CODE_SIGN_IDENTITY=- CODE_SIGN_ENTITLEMENTS= build
open build/Build/Products/Release/TimeCounter.app
```

Run the tests with `xcodebuild -scheme TimeCounter test`.

The project is split into three targets:

| Folder | What's in it |
|---|---|
| `App/` | The SwiftUI app: menu bar popover, main window, timeline, reports, preferences, and the socket server the command line talks to |
| `CLI/` | The `timecounter` command, the Claude Code hook handler, the MCP server and the Timemator importer |
| `Shared/` | The socket protocol, the agent setup and skill, and the session log reader, used by both |

Design tokens and components are documented in [`docs/design-system.md`](docs/design-system.md).

## License

[MIT](LICENSE) © 2026 Igor Duca

TimeCounter is an independent project. It is not affiliated with, endorsed by or sponsored by Timemator or its developer. Timemator is a trademark of its owner and is mentioned here only to describe the import feature.

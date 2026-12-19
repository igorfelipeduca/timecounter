<p align="center">
  <img src="docs/screenshots/icon.png" width="128" height="128" alt="TimeCounter icon">
</p>

<h1 align="center">TimeCounter</h1>

<p align="center">
  A native macOS time tracker for freelancers that lives in the menu bar<br>
  and starts counting by itself when you work with Claude Code.
</p>

<p align="center">
  <a href="../../releases/latest"><b>Download the latest release</b></a>
  ·
  macOS 26 or later
  ·
  <a href="#windows">Windows 10 and 11</a>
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

A Windows version lives in [`windows/`](windows/). It runs from the system tray on Windows 10 and 11 (x64) with the [WebView2 Runtime](https://developer.microsoft.com/microsoft-edge/webview2/), and keeps its own data, apart from the Mac app.

<p align="center">
  <img src="docs/screenshots/tracking-windows.png" alt="Windows tracking window with projects, folders, tasks and the day's entries">
</p>

1. Download [`TimeCounter-portable.zip`](https://github.com/igorfelipeduca/timecounter/releases/download/windows-v0.1.0/TimeCounter-portable.zip).
2. Right-click it, choose **Extract All** and keep `TimeCounter.exe` and `TimeCounterCLI.exe` in the same folder.
3. Open `TimeCounter.exe`. The timer shows up in the system tray.

The executables aren't signed, so the first time Windows shows "Windows protected your PC": click **More info › Run anyway**.

Windows builds from 0.2.0 support parallel Claude sessions, overlap reporting and the `entries`, `edit`, `add` and `delete` commands. The original 0.1.0 ZIP predates those features. Claude Code, Codex and OpenCode connect from **Settings › AI Agents**. The [Windows guide](windows/README.md) covers the agents, the command line and building from source.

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

### Sessions in parallel

Each Claude Code session has its own timer, and so do you: two sessions working on different tasks count at the same time, beside the timer you start by hand. A session's `start` and `stop` only touch its own timer, and its hooks keep that timer alive wherever it works; when you're already timing the folder's project by hand, its hooks keep your timer going instead of starting a second one. The menu bar shows how many timers are running, and the popover lists them, each with its own stop button.

Each task keeps its full time. Reports show alongside it how much of each project ran in parallel with other timers, and the clock time when the hours add up to more than it; the CSV export has the hours in parallel of every entry.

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
timecounter stop                           stop counting (from Claude Code, only that session's timer)
timecounter projects                       list projects, folders and tasks
timecounter entries [-p <project>] [-n <n>]
                                           list the latest entries with their numbers
timecounter edit <number> [--start <time>] [--end <time>] [--task <task>] [-p <project>]
                                           change an entry's times, task or project
timecounter add <task> --start <time> --end <time> [-p <project>]
                                           add a finished entry
timecounter delete <number>                delete an entry
timecounter usage --provider <ai> [...]    record the tokens an AI spent on the project (see AI usage above)
timecounter import-timemator [file]        import entries from Timemator (running it again doesn't duplicate)
timecounter hook                           receives Claude Code hook events on stdin
timecounter mcp                            MCP server over stdio
timecounter setup                          install the command, connect hooks and MCP, and install the skill
```

A time is `now`, `14:30` (on the entry's own day, or today for `add`), `2026-12-14 14:30` or ISO 8601. `entries` prints times in the same form, so a line can be copied back into `edit`. This is how an agent fixes a timer that ended early: `timecounter edit 262 --end now`.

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

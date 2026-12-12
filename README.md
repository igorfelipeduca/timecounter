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
  Free and open source (MIT)
</p>

<p align="center">
  <img src="docs/screenshots/tracking.png" alt="Tracking window with projects, folders, tasks and the day's entries">
</p>

## What it does

- **Menu bar timer.** The clock is always visible. Open it to see what's running, search tasks, restart a recent one and check today's, this week's and this month's totals.
- **One month at a time.** The tracking window shows a month: ‹ and › move between months, and every total in the tree and the entries list is for that month. Tasks stay in their project, so there's no need for a folder per month.
- **Projects › folders › tasks.** Each project has an hourly rate. Folders are optional, for sprints or anything else, and can override the rate and the colour or be marked non-billable.
- **Money as you go.** Every entry shows what it's worth, and every day, week and project shows its total.
- **Timeline.** A week calendar of everything you tracked, with the running entry drawn live.
- **Reports.** Day, week, month, year or a custom range, as a chart plus a breakdown by project, folder and task. Export to CSV or PDF.
- **Claude Code integration.** Hooks start the timer when you send a prompt and stop it after a few idle minutes. An MCP server lets Claude name the task it's working on, so entries come out labelled.
- **Text size.** ⌘+ and ⌘− scale the window and the menu bar popover, ⌘0 resets.
- **Light and dark**, accent colour, increased contrast and reduced transparency all follow the system.

The interface is in Brazilian Portuguese and amounts are in reais (R$).

<p align="center">
  <img src="docs/screenshots/menu-bar.png" width="300" alt="Menu bar popover in light mode">
  &nbsp;
  <img src="docs/screenshots/menu-bar-dark.png" width="300" alt="Menu bar popover in dark mode">
</p>

<p align="center">
  <img src="docs/screenshots/timeline.png" alt="Week timeline">
</p>

<p align="center">
  <img src="docs/screenshots/reports.png" alt="Weekly report with a chart and the task breakdown">
</p>

<p align="center">
  <img src="docs/screenshots/folder-editor.png" width="340" alt="Folder editor with name, project, colour, billing and hourly rate">
</p>

## Install

1. Download `TimeCounter.dmg` from the [latest release](../../releases/latest).
2. Open it and drag **TimeCounter** to **Applications**.
3. Open TimeCounter. The clock shows up in the menu bar.

The app is signed and notarized by Apple, so it opens without warnings.

## Connect it to Claude Code

In **Preferências › Claude Code**, click **Instalar comando e conectar ao Claude**, or run this once in a terminal:

```sh
/Applications/TimeCounter.app/Contents/Helpers/timecounter setup
```

Setup does three things:

- links the `timecounter` command into `~/.local/bin`;
- adds hooks to `~/.claude/settings.json` for prompt submit, tool use and stop, keeping the hooks you already have;
- registers the MCP server with `claude mcp add --scope user timecounter`.

After that, sending a prompt in a project folder starts the timer for the project whose folder matches, and the entry ends at the last activity once the session has been quiet for the idle limit (10 minutes by default, adjustable in Preferências).

## Command line

```text
timecounter status                         what's running now
timecounter start <task> [-p <project>]    start counting (without -p the project comes from the current folder)
timecounter stop                           stop counting
timecounter projects                       list projects, folders and tasks
timecounter import-timemator [file]        import entries from Timemator (running it again doesn't duplicate)
timecounter hook                           receives Claude Code hook events on stdin
timecounter mcp                            MCP server over stdio
timecounter setup                          install the command and connect hooks and MCP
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
| `Shared/` | The socket protocol and the Claude Code setup, used by both |

Design tokens and components are documented in [`docs/design-system.md`](docs/design-system.md).

## License

[MIT](LICENSE) © 2026 Igor Duca

TimeCounter is an independent project. It is not affiliated with, endorsed by or sponsored by Timemator or its developer. Timemator is a trademark of its owner and is mentioned here only to describe the import feature.

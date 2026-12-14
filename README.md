<p align="center">
  <img src="docs/screenshots/icon.png" width="128" height="128" alt="TimeCounter icon">
</p>

<h1 align="center">TimeCounter for macOS and Windows</h1>

<p align="center">
  Track freelance work from the Mac menu bar or the Windows system tray.<br>
  See what your time is worth. Track AI usage with Claude Code and Codex on both platforms, and OpenCode on Windows.
</p>

<p align="center">
  <a href="https://github.com/leobrqz/timecounter/releases/latest/download/TimeCounter-portable.zip"><b>Download for Windows 10 / 11</b> (x64 ZIP)</a>
  ·
  <a href="https://github.com/igorfelipeduca/timecounter/releases/latest"><b>Download for macOS 26+</b> (DMG)</a>
  ·
  <a href="#connect-it-to-your-ai-agents">AI agents</a>
  ·
  Free and open source (MIT)
</p>

<p align="center">
  <img src="docs/screenshots/tracking-windows.png" alt="Windows tracking panel with projects, folders, tasks and the day's entries">
</p>

## What it does

- **A timer within reach.** Click the menu bar or system tray icon to search tasks, restart a recent one and check your totals for today, this week and this month.
- **One month at a time.** Use ‹ and › to move between months. Project totals and time entries follow the selected month. Tasks stay in their project, so there's no need for a folder per month.
- **Projects › folders › tasks.** Each project has an hourly rate. Folders are optional, for sprints or anything else, and can override the rate and the colour or be marked non-billable.
- **Money as you go.** Every entry shows what it's worth, and every day, week and project shows its total.
- **Timeline.** A week calendar of everything you tracked, with the running entry drawn live.
- **Reports.** Day, week, month, year or a custom range, as a chart plus a breakdown by project, folder and task. Export to CSV or PDF.
- **Claude Code, Codex and OpenCode.** On Windows, Claude Code and Codex can start a timer when you send a prompt. OpenCode can control the timer on request.
- **AI usage per project.** Link a project folder to see token counts by agent and model in Reports. [Compare agent support](#connect-it-to-your-ai-agents).
- **Text size.** Use ⌘ on macOS or Ctrl on Windows with + and − to zoom, or with 0 to reset.
- **Light and dark themes.** Use the system appearance or choose a theme in Settings.
- **English, Portuguese and Spanish.** Pick a language in Settings.
- **Any currency.** Choose a currency for your rates and reports. Switching currencies changes the labels without converting amounts.

<p align="center">
  <img src="docs/screenshots/menu-bar.png" width="300" alt="macOS menu bar popover in light mode">
  &nbsp;
  <img src="docs/screenshots/menu-bar-dark.png" width="300" alt="macOS menu bar popover in dark mode">
</p>

<p align="center">
  <img src="docs/screenshots/tray-windows.png" width="300" alt="Windows system tray compact panel in light mode">
</p>

<p align="center">
  <img src="docs/screenshots/timeline.png" alt="Week timeline">
</p>

<p align="center">
  <img src="docs/screenshots/reports-windows.png" alt="Windows weekly report with a chart, the AI usage card and the task breakdown">
</p>

<p align="center">
  <img src="docs/screenshots/folder-editor.png" width="340" alt="macOS folder editor with name, project, colour, billing and hourly rate">
</p>

## Install

### Windows

The portable app runs on Windows 10 and 11 (x64) with the [Microsoft Edge WebView2 Runtime](https://developer.microsoft.com/microsoft-edge/webview2/#download). You can skip the [developer tools](#windows-development).

1. [Download TimeCounter for Windows](https://github.com/leobrqz/timecounter/releases/latest/download/TimeCounter-portable.zip).
2. Right-click `TimeCounter-portable.zip` and choose **Extract All**. Keep both files together.
3. Double-click **`TimeCounter.exe`**. The timer appears in the system tray.

Closing the window keeps the timer running. Choose **Quit** from the tray menu to exit. The executables are unsigned. See the [release notes and SHA-256 checksum](https://github.com/leobrqz/timecounter/releases/tag/windows-v0.1.0).

### macOS

macOS 26 or later.

1. Download `TimeCounter.dmg` from the [original macOS release](https://github.com/igorfelipeduca/timecounter/releases/latest).
2. Open it and drag **TimeCounter** to **Applications**.
3. Open TimeCounter. The clock appears in the menu bar.

## Connect it to your AI agents

Link a folder to a project to see token totals in **Reports**. Timer controls are optional.

| Agent | Windows | macOS |
|---|---|---|
| **Claude Code** | Token reports, automatic timer hooks and MCP | Token reports, hooks, MCP and skill |
| **Codex** | Token reports, automatic timer hooks and MCP | Token reports, skill and optional MCP |
| **OpenCode** | Token reports, a timer skill and local MCP configuration | No built-in integration |

### Windows agent setup

Open **Settings › AI Agents** and click **Connect** beside each agent you use. Restart that agent and review any hook prompts. Ask it to list your projects or start a timer for an existing project.

If you prefer PowerShell, run the matching command from the extracted folder.

```powershell
.\TimeCounterCLI.exe setup claude
.\TimeCounterCLI.exe setup codex
.\TimeCounterCLI.exe setup opencode
```

OpenCode can also use the command line through the installed skill. See the [Windows guide](windows/README.md#ai-agents) for configuration files, backups and troubleshooting.

### macOS agent setup

In **Settings › AI Agents**, click **Install Command and Connect to Agents**, or run this once in Terminal.

```sh
/Applications/TimeCounter.app/Contents/Helpers/timecounter setup
```

Setup links `timecounter` into `~/.local/bin`, adds Claude Code hooks, registers the Claude Code MCP server and installs the TimeCounter skill for Claude Code, Codex and Cursor where present.

To give Codex access to the timer, run `codex mcp add timecounter -- ~/.local/bin/timecounter mcp`.

## Command line

### Windows commands

Run these commands in PowerShell from the extracted folder. An agent such as OpenCode can run the same commands using the full path to `TimeCounterCLI.exe`.

```powershell
.\TimeCounterCLI.exe project add "Studio"
.\TimeCounterCLI.exe start "Design review" -p "Studio"
.\TimeCounterCLI.exe status
.\TimeCounterCLI.exe stop
```

Use `.\TimeCounterCLI.exe usage` to see recorded token totals. See [all Windows commands](https://github.com/leobrqz/timecounter/blob/windows/windows/README.md#command-line).

### macOS commands

```text
timecounter status                         what's running now
timecounter start <task> [-p <project>]    start counting (without -p the project comes from the current folder)
timecounter stop                           stop counting
timecounter projects                       list projects, folders and tasks
timecounter usage --provider <ai> [...]    record the tokens an AI spent on the project
timecounter import-timemator [file]        import entries from Timemator (running it again doesn't duplicate)
timecounter hook                           receives Claude Code hook events on stdin
timecounter mcp                            MCP server over stdio
timecounter setup                          install the command, connect hooks and MCP, and install the skill
```

Agents that don’t keep session logs can record usage from a linked folder on macOS.

```sh
timecounter usage --provider Cursor --model gpt-5 --input 12000 --output 3400
```

### Coming from Timemator

On Windows, run `.\TimeCounterCLI.exe import-timemator "C:\path\to\database.sqlite"`. On macOS, use `timecounter import-timemator [file]`. Omitting the path on macOS selects the Setapp database. TimeCounter imports finished entries and skips duplicates.

## Your data

TimeCounter stores your data locally. No account is required.

- **Windows** — `%APPDATA%\TimeCounter\timecounter.sqlite3`
- **macOS** — `~/Library/Application Support/TimeCounter`

## Build from source

These instructions are for developers. If you downloaded the app, follow [Install](#install).

### Windows development

The Windows app lives on the [`windows` branch](https://github.com/leobrqz/timecounter/tree/windows). See the [Windows build guide](https://github.com/leobrqz/timecounter/blob/windows/windows/README.md#build-from-source) for prerequisites and packaging commands.

### macOS development

You need Xcode 26 or later and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
git clone https://github.com/igorfelipeduca/timecounter.git
cd timecounter
xcodegen generate
open TimeCounter.xcodeproj
```

Set your own team in **Signing & Capabilities** before running. You can also build without a team in Terminal.

```sh
xcodebuild -project TimeCounter.xcodeproj -scheme TimeCounter -configuration Release \
  -derivedDataPath build CODE_SIGN_IDENTITY=- CODE_SIGN_ENTITLEMENTS= build
open build/Build/Products/Release/TimeCounter.app
```

Run the tests with `xcodebuild -scheme TimeCounter test`.

The macOS project has three targets.

| Folder | What's in it |
|---|---|
| `App/` | The SwiftUI app with its menu bar popover, main window, timeline, reports, preferences, and the socket server the command line talks to |
| `CLI/` | The `timecounter` command, the Claude Code hook handler, the MCP server and the Timemator importer |
| `Shared/` | The socket protocol, the agent setup and skill, and the session log reader, used by both |

Design tokens and components are documented in [`docs/design-system.md`](docs/design-system.md).

## License

[MIT](LICENSE) © 2026 Igor Duca

TimeCounter is an independent project. It is not affiliated with, endorsed by or sponsored by Timemator or its developer. Timemator is a trademark of its owner and is mentioned here only to describe the import feature.

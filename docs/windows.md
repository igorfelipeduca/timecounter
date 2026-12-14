# TimeCounter for Windows

## Goal

Bring TimeCounter to Windows with the same visual hierarchy, core workflows and attention to detail as the macOS app. The timer must keep running while the panel is closed and use little power in the background.

## Fork layout

The Windows work lives on the `windows` branch under `windows/`, leaving the Swift/macOS app and its build untouched. The Windows app is self-contained and can be proposed upstream separately; publishing and opening a pull request are separate steps.

## Architecture

- Rust owns the timer, business rules, persistence, shortcuts and notification-area icon. Durations come from recorded timestamps, so the clock does not depend on the UI render loop.
- Tauri 2 manages windows and the bridge between the native app and the interface. The panel opens from the notification area. Closing the last window releases the WebView while the Rust process and the timer remain alive; **Quit** in the tray menu exits the app.
- Svelte, TypeScript, CSS and the Windows WebView2 render the interface. The distribution needs no C#, .NET, Electron or development server.
- SQLite stores projects, folders, tasks, entries, settings and AI usage locally. Reopening the panel restores the state, and history persists between runs.
- AI usage is imported in the background. The importer remembers the last byte read from every Claude Code and Codex session file, reads only newly appended lines in bounded batches, and ignores duplicate message IDs. Truncated or rotated files are detected and restarted safely, so launching the app does not scan the entire history again.
- OpenCode usage is read from its local SQLite database in batches. Only linked projects contribute to usage totals. The optional **OpenCode auto timer** polls the same database read-only (linked folders, recent messages, activity timestamp) and owns only its `opencode` entry; manual and other agent timers are never interrupted. On OpenCode 2.2.5, `mcp list --standalone` can report an empty list while the server is still bootstrapping, so validate against a running service or the log line `mcp connected … tools=5`. See [agent setup](../windows/README.md#ai-agents) for individual controls.
- The integrated title bar has one icon and name on the left, vector minimize, maximize/restore and close buttons on the right, and light and dark colours. The bar is a drag region, double-click maximizes or restores, and the window keeps edge resizing and Windows Snap. Closing it releases the WebView and keeps the timer in the notification area. The tray popover keeps its compact borderless presentation.

## Experience

Use the [design system](design-system.md) and the [original screenshots](screenshots/) as references. Reproduce the visual hierarchy, spacing, typography with compatible fonts, colours, corners, translucency and animation. Keep glass on controls and floating surfaces, with readable backgrounds for data. Support light and dark themes, display scaling, the keyboard and accessibility preferences.

Validate the tray panel, task tree, time entry and editing, timeline, reports and charts, settings and the other macOS flows. Record coverage and any platform differences.

## Install

You need Windows 10 or 11 (x64) with the WebView2 Runtime. The portable package already includes everything else.

[Download the Windows x64 ZIP](https://github.com/leobrqz/timecounter/releases/download/windows-v0.1.0/TimeCounter-portable.zip), extract both files and open **`TimeCounter.exe`**. Keep `TimeCounterCLI.exe` beside it for the command line and agent integrations.

Developers can follow the [Windows build guide](../windows/README.md#build-from-source) to compile and package the app.

## Use

The timer lives in the notification area. Click its icon to open the compact panel with the running timer, recent tasks and today's, this week's and this month's totals. Open the main window for tracking, timeline, reports and settings.

Closing the main window or the panel keeps the timer running. **Quit** in the tray menu exits the app. Theme, language, currency, idle time, zoom, contrast and reduced transparency are in **Settings**.

**Ctrl+=** and **Ctrl+-** zoom the interface between 80% and 150%, and **Ctrl+0** resets it. **Space** starts the selected task or pauses the running one. The interface is available in English, Portuguese and Spanish.

Data lives in `%APPDATA%\TimeCounter\timecounter.sqlite3`. The command line provides `status`, `project add <name>`, `start <task> -p <project>`, `stop`, `projects`, `usage`, `import-timemator <path>`, `setup`, `hook` and `mcp`. See the [root README](../README.md#windows) and the [Windows build guide](../windows/README.md) for the complete command line and agent setup.

## Delivery and validation

Distribute a portable ZIP for Windows x64 with `TimeCounter.exe` at its root. Extracting and opening the executable should be enough on a system with WebView2. Document the prerequisites, where data lives, and how to build, run, update and quit.

Verify the extracted package in a clean folder with disposable data. Check persistence, single-instance behaviour, reopening, quitting, idle use with and without the panel, and screen fidelity in both themes. Record measured results and limitations.

## Compatibility

The Windows app uses native Windows fonts and controls, so typography and some details may differ from macOS. The timer, data model, shortcuts and core workflows are shared across both versions.

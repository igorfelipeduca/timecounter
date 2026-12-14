# TimeCounter for Windows

The Windows app uses Rust, Tauri 2, Svelte/TypeScript, Vite and SQLite. Data lives in `%APPDATA%\TimeCounter\timecounter.sqlite3`.

## Build

You need Windows 10 or 11 (x64) with the WebView2 Runtime, Rust with the MSVC toolchain, Node.js, and the Visual Studio C++ build tools.

```powershell
npm install
npm run build
cargo build --release --bins
.\scripts\package-portable.ps1
```

The script writes `release\TimeCounter-portable.zip`, with `TimeCounter.exe` and `TimeCounterCLI.exe` at its root. Extract the ZIP and run `TimeCounter.exe`.

## Use

The timer lives in the notification area, and closing the panel keeps it running; **Quit** in the tray menu exits the app. **Ctrl+=** and **Ctrl+-** zoom between 80% and 150%, **Ctrl+0** resets it, and **Space** starts the selected task or pauses the running one. Theme, language, currency, idle time and contrast are in **Settings**.

See the [root README](../README.md#windows) for the command line and agent setup.

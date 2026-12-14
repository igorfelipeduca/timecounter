import Foundation

let usage = """
usage: timecounter <command>

  status                          what is counting right now: your timer, then the ones running beside it
  start <task> [-p <project>]     starts counting (without -p, the project comes from the current folder)
  stop                            stops counting
                                  each Claude session has its own timer, and start and stop only touch the caller's
  projects                        lists projects, folders and tasks
  entries [-p <project>] [-n <count>]
                                  lists the latest entries with their numbers (10 by default)
  edit <number> [--start <time>] [--end <time>] [--task <task>] [-p <project>]
                                  changes an entry; a time is now, 14:30 (on the entry's day), 2026-12-14 14:30 or ISO 8601
  add <task> --start <time> --end <time> [-p <project>]
                                  adds a finished entry (without -p, the project comes from the current folder)
  delete <number>                 deletes an entry
  usage --provider <ai> [--model <model>] [--tokens <n> | --input <n> --output <n>] [-p <project>]
                                  notes the tokens an AI spent in the project (Claude Code and Codex are read on their own)
  import-timemator [file]         brings in the Timemator entries (running it again doesn't duplicate)
  hook                            takes Claude Code hook events on stdin
  mcp                             MCP server (stdio) for Claude
  setup                           installs the command in ~/.local/bin, connects hooks and MCP to Claude Code and the skill to the agents

"""

let args = Array(CommandLine.arguments.dropFirst())
let cwd = FileManager.default.currentDirectoryPath
var rest = Array(args.dropFirst())

/// Removes an option and its value from `rest` and returns the value.
func take(_ names: String...) -> String? {
    guard let i = rest.firstIndex(where: names.contains), i + 1 < rest.count else { return nil }
    defer { rest.removeSubrange(i...(i + 1)) }
    return rest[i + 1]
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

/// The entry number given as the first argument, with or without its "#".
func entryNumber() -> Int {
    guard let id = rest.first.flatMap({ Int($0.trimmingPrefix("#")) }) else { fail("Say which entry, by the number timecounter entries shows") }
    return id
}

/// Sends to the running app, opening it in the background first when the socket isn't there.
func send(_ request: Request) throws -> Response {
    if let response = try? IPC.send(request) { return response }
    try launchApp()
    for _ in 0..<40 {
        Thread.sleep(forTimeInterval: 0.25)
        if let response = try? IPC.send(request) { return response }
    }
    return try IPC.send(request)
}

func launchApp() throws {
    let executable = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
    let bundle = executable.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let open = Process()
    open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    open.arguments = bundle.pathExtension == "app" ? ["-g", bundle.path] : ["-g", "-b", IPC.bundleID]
    try open.run()
    open.waitUntilExit()
}

func describe(_ response: Response) -> String {
    if let projects = response.projects, !projects.isEmpty {
        return projects.map { project in
            let folder = project.folder.map { "  (\($0))" } ?? ""
            let tasks = project.tasks.map { "  - \($0)" }.joined(separator: "\n")
            return "\(project.name)\(folder)" + (tasks.isEmpty ? "" : "\n\(tasks)")
        }.joined(separator: "\n")
    }
    return response.message
}

func run(_ request: Request) -> Never {
    do {
        let response = try send(request)
        let text = describe(response)
        if response.ok {
            print(text)
            exit(0)
        }
        FileHandle.standardError.write(Data((text + "\n").utf8))
        exit(1)
    } catch {
        FileHandle.standardError.write(Data("\(error)\n".utf8))
        exit(1)
    }
}

switch args.first {
case "status":
    run(Request(command: .status, session: agentSession))
case "stop":
    run(Request(command: .stop, session: agentSession))
case "projects":
    run(Request(command: .projects))
case "import-timemator":
    let store = args.dropFirst().first.map { URL(fileURLWithPath: $0) } ?? Timemator.defaultStore
    do {
        // shortcut: one request, and the app reads at most 1 MB per line (about 6,000 entries); split it if a history ever gets that big.
        run(Request(command: .importEntries, entries: try Timemator.entries(store: store)))
    } catch {
        FileHandle.standardError.write(Data("\(error)\n".utf8))
        exit(1)
    }
case "start":
    let project = take("-p", "--project")
    let task = rest.joined(separator: " ")
    run(Request(command: .start, task: task.isEmpty ? nil : task, project: project, cwd: cwd, source: agentSession == nil ? "manual" : "claude", session: agentSession))
case "entries":
    run(Request(command: .entries, project: take("-p", "--project"), limit: take("-n").flatMap { Int($0) }))
case "edit":
    let start = take("--start"), end = take("--end"), task = take("--task"), project = take("-p", "--project")
    run(Request(command: .edit, task: task, project: project, id: entryNumber(), start: start, end: end))
case "add":
    let start = take("--start"), end = take("--end"), project = take("-p", "--project")
    let task = rest.joined(separator: " ")
    run(Request(command: .add, task: task.isEmpty ? nil : task, project: project, cwd: cwd, start: start, end: end))
case "delete":
    run(Request(command: .delete, id: entryNumber()))
case "usage":
    guard let provider = take("--provider") else { fail("Say which AI with --provider") }
    let report = UsageReport(provider: provider, model: take("--model"), inputTokens: take("--input").flatMap { Int($0) },
                             outputTokens: take("--output").flatMap { Int($0) }, tokens: take("--tokens").flatMap { Int($0) })
    run(Request(command: .usage, project: take("-p", "--project"), cwd: cwd, usage: report))
case "hook":
    // Never fail or print: UserPromptSubmit stdout would be added to Claude's context.
    let input = FileHandle.standardInput.readDataToEndOfFile()
    let event = (try? JSONSerialization.jsonObject(with: input)) as? [String: Any]
    let folder = event?["cwd"] as? String ?? cwd
    let session = event?["session_id"] as? String ?? agentSession
    _ = try? send(Request(command: .heartbeat, cwd: folder, source: "claude", session: session))
    exit(0)
case "mcp":
    MCPServer.run()
case "setup":
    do {
        try ClaudeSetup.install(helper: URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath())
        let status = ClaudeSetup.status()
        print("command: \(status.cli ? "ok" : "missing")  hooks: \(status.hooks ? "ok" : "missing")  mcp: \(status.mcp ? "ok" : "missing")  skill: \(status.skill ? "ok" : "missing")")
        exit(status.isComplete ? 0 : 1)
    } catch {
        FileHandle.standardError.write(Data("\(error)\n".utf8))
        exit(1)
    }
default:
    print(usage)
    exit(args.isEmpty || args.first == "help" || args.first == "-h" || args.first == "--help" ? 0 : 1)
}

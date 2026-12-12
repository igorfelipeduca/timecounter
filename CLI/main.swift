import Foundation

let usage = """
uso: timecounter <comando>

  status                          o que está contando agora
  start <tarefa> [-p <projeto>]   começa a contar (sem -p, o projeto vem da pasta atual)
  stop                            para de contar
  projects                        lista projetos, pastas e tarefas
  usage --provider <ia> [--model <modelo>] [--tokens <n> | --input <n> --output <n>] [-p <projeto>]
                                  anota os tokens que uma IA gastou no projeto (o Claude Code e o Codex são lidos sozinhos)
  import-timemator [arquivo]      traz os registros do Timemator (rodar de novo não duplica)
  hook                            recebe eventos dos hooks do Claude Code pelo stdin
  mcp                             servidor MCP (stdio) para o Claude
  setup                           instala o comando em ~/.local/bin, conecta hooks e MCP ao Claude Code e a skill aos agentes

"""

let args = Array(CommandLine.arguments.dropFirst())
let cwd = FileManager.default.currentDirectoryPath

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
    run(Request(command: .status))
case "stop":
    run(Request(command: .stop))
case "projects":
    run(Request(command: .projects))
case "import-timemator":
    let store = args.dropFirst().first.map { URL(fileURLWithPath: $0) } ?? Timemator.defaultStore
    do {
        // shortcut: one request, and the app reads at most 1 MB per line (about 6.000 entries); split it if a history ever gets that big.
        run(Request(command: .importEntries, entries: try Timemator.entries(store: store)))
    } catch {
        FileHandle.standardError.write(Data("\(error)\n".utf8))
        exit(1)
    }
case "start":
    var rest = Array(args.dropFirst())
    var project: String?
    if let i = rest.firstIndex(where: { $0 == "-p" || $0 == "--project" }), i + 1 < rest.count {
        project = rest[i + 1]
        rest.removeSubrange(i...(i + 1))
    }
    let task = rest.joined(separator: " ")
    run(Request(command: .start, task: task.isEmpty ? nil : task, project: project, cwd: cwd, source: "manual"))
case "usage":
    var rest = Array(args.dropFirst())
    func take(_ names: String...) -> String? {
        guard let i = rest.firstIndex(where: names.contains), i + 1 < rest.count else { return nil }
        defer { rest.removeSubrange(i...(i + 1)) }
        return rest[i + 1]
    }
    guard let provider = take("--provider") else {
        FileHandle.standardError.write(Data("Diga qual IA com --provider\n".utf8))
        exit(1)
    }
    let report = UsageReport(provider: provider, model: take("--model"), inputTokens: take("--input").flatMap { Int($0) },
                             outputTokens: take("--output").flatMap { Int($0) }, tokens: take("--tokens").flatMap { Int($0) })
    run(Request(command: .usage, project: take("-p", "--project"), cwd: cwd, usage: report))
case "hook":
    // Never fail or print: UserPromptSubmit stdout would be added to Claude's context.
    let input = FileHandle.standardInput.readDataToEndOfFile()
    let event = (try? JSONSerialization.jsonObject(with: input)) as? [String: Any]
    let folder = event?["cwd"] as? String ?? cwd
    _ = try? send(Request(command: .heartbeat, cwd: folder, source: "claude"))
    exit(0)
case "mcp":
    MCPServer.run()
case "setup":
    do {
        try ClaudeSetup.install(helper: URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath())
        let status = ClaudeSetup.status()
        print("comando: \(status.cli ? "ok" : "falta")  hooks: \(status.hooks ? "ok" : "falta")  mcp: \(status.mcp ? "ok" : "falta")  skill: \(status.skill ? "ok" : "falta")")
        exit(status.isComplete ? 0 : 1)
    } catch {
        FileHandle.standardError.write(Data("\(error)\n".utf8))
        exit(1)
    }
default:
    print(usage)
    exit(args.isEmpty || args.first == "help" || args.first == "-h" || args.first == "--help" ? 0 : 1)
}

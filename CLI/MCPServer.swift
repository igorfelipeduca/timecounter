import Foundation

/// Minimal MCP server over stdio (newline-delimited JSON-RPC 2.0) exposing the timer as tools.
enum MCPServer {
    static let instructions = """
    TimeCounter tracks the user's work time by project and task. When you start working on a task \
    (a ticket, a feature, a bug), call start_task with a short, recognizable name, like \
    "LUM-214 Goals screen". When the task is done, call stop_timer. The project comes from the current folder; \
    hooks already keep the timer alive while there is activity and pause it on their own when activity stops. \
    Each Claude session has its own timer, running beside the user's and other sessions': these tools only \
    start and stop yours.
    """

    static let tools: [[String: Any]] = [
        tool("timer_status", "Shows this session's timer, then the other timers running beside it."),
        tool("start_task",
             "Starts counting time for a task, ending this session's previous timer; other timers keep running. Use it when you start working on a task.",
             properties: [
                "task": ["type": "string", "description": "Short task name, e.g. \"LUM-214 Goals screen\""],
                "project": ["type": "string", "description": "Project name. Leave it out to use the project linked to the current folder."],
             ],
             required: ["task"]),
        tool("stop_timer", "Stops this session's timer. Use it when the task is done."),
        tool("list_projects", "Lists the projects, the folders linked to them and their tasks."),
        tool("report_usage",
             "Notes how many tokens an AI spent in the current folder's project. Claude Code and Codex are read on their own; use it for the others.",
             properties: [
                "provider": ["type": "string", "description": "AI name, e.g. \"Cursor\""],
                "model": ["type": "string", "description": "Model used, if known"],
                "input_tokens": ["type": "integer"],
                "output_tokens": ["type": "integer"],
                "tokens": ["type": "integer", "description": "Total, when input and output can't be told apart"],
                "project": ["type": "string", "description": "Project name. Leave it out to use the project linked to the current folder."],
             ],
             required: ["provider"]),
    ]

    static func tool(_ name: String, _ description: String, properties: [String: Any] = [:], required: [String] = []) -> [String: Any] {
        ["name": name, "description": description,
         "inputSchema": ["type": "object", "properties": properties, "required": required]]
    }

    static func run() -> Never {
        while let line = readLine() {
            guard let message = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any],
                  let id = message["id"] else { continue } // notifications need no reply
            let method = message["method"] as? String ?? ""
            let params = message["params"] as? [String: Any] ?? [:]
            switch method {
            case "initialize":
                reply(id, result: [
                    "protocolVersion": params["protocolVersion"] as? String ?? "2025-06-18",
                    "capabilities": ["tools": [String: Any]()],
                    "serverInfo": ["name": "timecounter", "version": "0.1.0"],
                    "instructions": instructions,
                ])
            case "tools/list":
                reply(id, result: ["tools": tools])
            case "tools/call":
                reply(id, result: call(params["name"] as? String ?? "", params["arguments"] as? [String: Any] ?? [:]))
            case "ping":
                reply(id, result: [String: Any]())
            default:
                write(["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "Unknown method: \(method)"]])
            }
        }
        exit(0)
    }

    static func call(_ name: String, _ arguments: [String: Any]) -> [String: Any] {
        let request: Request
        switch name {
        case "timer_status": request = Request(command: .status, session: agentSession)
        case "stop_timer": request = Request(command: .stop, session: agentSession)
        case "list_projects": request = Request(command: .projects)
        case "start_task":
            request = Request(command: .start, task: arguments["task"] as? String,
                              project: arguments["project"] as? String, cwd: cwd, source: "claude", session: agentSession)
        case "report_usage":
            let report = UsageReport(provider: arguments["provider"] as? String ?? "", model: arguments["model"] as? String,
                                     inputTokens: arguments["input_tokens"] as? Int, outputTokens: arguments["output_tokens"] as? Int,
                                     tokens: arguments["tokens"] as? Int)
            request = Request(command: .usage, project: arguments["project"] as? String, cwd: cwd, usage: report)
        default:
            return text("Ferramenta desconhecida: \(name)", isError: true)
        }
        do {
            let response = try send(request)
            return text(describe(response), isError: !response.ok)
        } catch {
            return text("\(error)", isError: true)
        }
    }

    static func text(_ message: String, isError: Bool) -> [String: Any] {
        ["content": [["type": "text", "text": message]], "isError": isError]
    }

    static func reply(_ id: Any, result: [String: Any]) {
        write(["jsonrpc": "2.0", "id": id, "result": result])
    }

    static func write(_ object: [String: Any]) {
        guard var data = try? JSONSerialization.data(withJSONObject: object) else { return }
        data.append(UInt8(ascii: "\n"))
        FileHandle.standardOutput.write(data)
    }
}

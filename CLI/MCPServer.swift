import Foundation

/// Minimal MCP server over stdio (newline-delimited JSON-RPC 2.0) exposing the timer as tools.
enum MCPServer {
    static let instructions = """
    TimeCounter conta o tempo de trabalho de quem usa o app por projeto e tarefa. Ao começar a trabalhar numa \
    tarefa (um ticket, uma feature, um bug), chame start_task com um nome curto e reconhecível, como \
    "LUM-214 Tela de metas". Ao terminar a tarefa, chame stop_timer. O projeto vem da pasta atual; \
    hooks já mantêm o timer vivo enquanto há atividade e pausam sozinhos quando ela para.
    """

    static let tools: [[String: Any]] = [
        tool("timer_status", "Mostra o que o TimeCounter está contando agora."),
        tool("start_task",
             "Começa a contar o tempo de uma tarefa (para o timer que estiver rodando). Use ao começar a trabalhar numa tarefa.",
             properties: [
                "task": ["type": "string", "description": "Nome curto da tarefa, ex: \"LUM-214 Tela de metas\""],
                "project": ["type": "string", "description": "Nome do projeto. Omita para usar o projeto ligado à pasta atual."],
             ],
             required: ["task"]),
        tool("stop_timer", "Para de contar o tempo. Use quando a tarefa terminar."),
        tool("list_projects", "Lista os projetos, as pastas ligadas a eles e suas tarefas."),
        tool("report_usage",
             "Anota quantos tokens uma IA gastou no projeto da pasta atual. O Claude Code e o Codex já são lidos sozinhos; use para as outras.",
             properties: [
                "provider": ["type": "string", "description": "Nome da IA, ex: \"Cursor\""],
                "model": ["type": "string", "description": "Modelo usado, se souber"],
                "input_tokens": ["type": "integer"],
                "output_tokens": ["type": "integer"],
                "tokens": ["type": "integer", "description": "Total, quando não dá pra separar entrada e saída"],
                "project": ["type": "string", "description": "Nome do projeto. Omita para usar o projeto ligado à pasta atual."],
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
                write(["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "Método desconhecido: \(method)"]])
            }
        }
        exit(0)
    }

    static func call(_ name: String, _ arguments: [String: Any]) -> [String: Any] {
        let request: Request
        switch name {
        case "timer_status": request = Request(command: .status)
        case "stop_timer": request = Request(command: .stop)
        case "list_projects": request = Request(command: .projects)
        case "start_task":
            request = Request(command: .start, task: arguments["task"] as? String,
                              project: arguments["project"] as? String, cwd: cwd, source: "claude")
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

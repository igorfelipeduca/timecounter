import Foundation

/// Installs the `timecounter` command and connects it to the AI agents: hooks in ~/.claude/settings.json,
/// the MCP server through `claude mcp add`, and the skill in every agent's skills folder.
/// Used by the Preferences button and `timecounter setup`.
nonisolated enum ClaudeSetup {
    struct Status: Equatable {
        var cli: Bool
        var hooks: Bool
        var mcp: Bool
        var skill: Bool
        var isComplete: Bool { cli && hooks && mcp && skill }
    }

    static let hookEvents = ["UserPromptSubmit", "PostToolUse", "Stop"]
    static var home: URL { FileManager.default.homeDirectoryForCurrentUser }
    static var linkURL: URL { home.appending(path: ".local/bin/timecounter") }
    static var settingsURL: URL { home.appending(path: ".claude/settings.json") }
    static var claudeJSONURL: URL { home.appending(path: ".claude.json") }
    static var hookCommand: String { "\(linkURL.path) hook" }

    static func status() -> Status {
        let cli = (try? FileManager.default.destinationOfSymbolicLink(atPath: linkURL.path)) != nil
            && FileManager.default.isExecutableFile(atPath: linkURL.path)
        let hooksJSON = (readJSON(settingsURL)?["hooks"] as? [String: Any]) ?? [:]
        let hooks = hookEvents.allSatisfy { event in
            ((hooksJSON[event] as? [[String: Any]]) ?? []).contains(where: isOurs)
        }
        let mcp = (readJSON(claudeJSONURL)?["mcpServers"] as? [String: Any])?["timecounter"] != nil
        return Status(cli: cli, hooks: hooks, mcp: mcp, skill: AgentSkill.isInstalled)
    }

    static func install(helper: URL) throws {
        let current = status()
        if !current.cli { try installLink(to: helper) }
        if !current.hooks { try installHooks() }
        if !current.mcp { try installMCP() }
        if !current.skill { try AgentSkill.install() }
    }

    private static func installLink(to helper: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: linkURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if (try? fm.destinationOfSymbolicLink(atPath: linkURL.path)) != nil {
            try fm.removeItem(at: linkURL)
        } else if fm.fileExists(atPath: linkURL.path) {
            throw IPCError(description: String(localized: "There's already a file at \(linkURL.path) that isn't TimeCounter's"))
        }
        try fm.createSymbolicLink(at: linkURL, withDestinationURL: helper)
    }

    /// Adds one hook entry per event and leaves every other key as it was. Keeps a copy of the original
    /// next to it, because the file is rewritten with sorted keys.
    private static func installHooks() throws {
        let target = settingsURL.resolvingSymlinksInPath()
        var json: [String: Any] = [:]
        if FileManager.default.fileExists(atPath: target.path) {
            let data = try Data(contentsOf: target)
            guard let parsed = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw IPCError(description: String(localized: "\(target.path) isn't a JSON object"))
            }
            json = parsed
            try data.write(to: target.appendingPathExtension("bak-timecounter"))
        }
        var hooks = json["hooks"] as? [String: Any] ?? [:]
        for event in hookEvents {
            var entries = hooks[event] as? [[String: Any]] ?? []
            guard !entries.contains(where: isOurs) else { continue }
            var entry: [String: Any] = ["hooks": [["type": "command", "command": hookCommand, "timeout": 15]]]
            if event == "PostToolUse" { entry["matcher"] = "*" }
            entries.append(entry)
            hooks[event] = entries
        }
        json["hooks"] = hooks
        let out = try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try out.write(to: target, options: .atomic)
    }

    /// ~/.claude.json is rewritten by Claude Code all the time, so the MCP entry goes through its own CLI.
    private static func installMCP() throws {
        let shell = Process()
        shell.executableURL = URL(fileURLWithPath: "/bin/zsh")
        shell.arguments = ["-lc", "claude mcp add --scope user timecounter -- \"\(linkURL.path)\" mcp"]
        let errors = Pipe()
        shell.standardError = errors
        shell.standardOutput = FileHandle.nullDevice
        try shell.run()
        shell.waitUntilExit()
        guard shell.terminationStatus == 0 else {
            let message = String(data: errors.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            throw IPCError(description: String(localized: "claude mcp add failed: \(message.trimmingCharacters(in: .whitespacesAndNewlines))"))
        }
    }

    private static func isOurs(_ entry: [String: Any]) -> Bool {
        ((entry["hooks"] as? [[String: Any]]) ?? []).contains { ($0["command"] as? String)?.contains("timecounter hook") == true }
    }

    private static func readJSON(_ url: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: url.resolvingSymlinksInPath()) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }
}

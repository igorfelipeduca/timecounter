import Foundation

/// Tokens read from one line of an agent's session log.
nonisolated struct UsageDelta: Equatable {
    var provider: String
    var model: String
    var cwd: String
    var date: Date
    var input = 0
    var output = 0
    /// Cache reads and writes.
    var cached = 0
}

/// Where each log was read up to, so every scan only parses new lines.
nonisolated struct UsageScanState: Codable {
    struct File: Codable {
        var offset: UInt64 = 0
        /// Codex logs name the folder and model once, then report tokens as running totals.
        var cwd: String?
        var model: String?
        var totals: [Int]?
    }

    var files: [String: File] = [:]
    /// Claude Code writes the same message again when a session is resumed or a reply is split.
    var seen: [String: Date] = [:]
}

/// Reads token usage from the logs Claude Code and Codex keep on disk.
nonisolated enum UsageReader {
    static let claude = "Claude Code"
    static let codex = "Codex"
    /// Providers read from disk; their own `timecounter usage` reports would count twice.
    static let automatic = [claude, codex]

    static var home: URL { FileManager.default.homeDirectoryForCurrentUser }
    static var claudeRoot: URL { home.appending(path: ".claude/projects") }
    static var codexRoot: URL { home.appending(path: ".codex/sessions") }

    static func scan(_ state: inout UsageScanState, claudeRoot: URL = claudeRoot, codexRoot: URL = codexRoot, now: Date = .now) -> [UsageDelta] {
        var deltas: [UsageDelta] = []
        var seen = state.seen
        for url in logs(in: claudeRoot) {
            state.files[url.path] = read(url, state.files[url.path] ?? .init()) { line, _ in
                claudeLine(line, &seen).map { deltas.append($0) }
            }
        }
        state.seen = seen
        for url in logs(in: codexRoot) {
            state.files[url.path] = read(url, state.files[url.path] ?? .init()) { line, file in
                codexLine(line, &file).map { deltas.append($0) }
            }
        }
        let cutoff = now.addingTimeInterval(-60 * 86_400)
        state.seen = state.seen.filter { $0.value > cutoff }
        return deltas
    }

    static func logs(in root: URL) -> [URL] {
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else { return [] }
        return walker.compactMap { $0 as? URL }.filter { $0.pathExtension == "jsonl" }
    }

    /// Hands each complete new line to `parse`; a line still being written waits for the next scan.
    static func read(_ url: URL, _ start: UsageScanState.File, parse: (Data, inout UsageScanState.File) -> Void) -> UsageScanState.File {
        var file = start
        guard let handle = try? FileHandle(forReadingFrom: url) else { return file }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        if size < file.offset { file = .init() } // the log was replaced
        guard size > file.offset, (try? handle.seek(toOffset: file.offset)) != nil,
              let data = try? handle.readToEnd(), let last = data.lastIndex(of: UInt8(ascii: "\n")) else { return file }
        for line in data[..<last].split(separator: UInt8(ascii: "\n")) {
            parse(Data(line), &file)
        }
        file.offset += UInt64(last - data.startIndex + 1)
        return file
    }

    static func claudeLine(_ line: Data, _ seen: inout [String: Date]) -> UsageDelta? {
        guard let json = object(line), json["type"] as? String == "assistant",
              let message = json["message"] as? [String: Any],
              let id = message["id"] as? String, seen[id] == nil,
              let usage = message["usage"] as? [String: Any],
              let model = message["model"] as? String, !model.hasPrefix("<"),
              let cwd = json["cwd"] as? String,
              let date = (json["timestamp"] as? String).flatMap(parseDate) else { return nil }
        seen[id] = date
        return UsageDelta(
            provider: claude, model: model, cwd: cwd, date: date,
            input: int(usage["input_tokens"]),
            output: int(usage["output_tokens"]),
            cached: int(usage["cache_creation_input_tokens"]) + int(usage["cache_read_input_tokens"])
        )
    }

    static func codexLine(_ line: Data, _ file: inout UsageScanState.File) -> UsageDelta? {
        guard let json = object(line), let payload = json["payload"] as? [String: Any] else { return nil }
        if let cwd = payload["cwd"] as? String { file.cwd = cwd }
        if let model = payload["model"] as? String { file.model = model }
        guard payload["type"] as? String == "token_count",
              let total = (payload["info"] as? [String: Any])?["total_token_usage"] as? [String: Any],
              let cwd = file.cwd,
              let date = (json["timestamp"] as? String).flatMap(parseDate) else { return nil }
        // Codex counts cached input inside input_tokens.
        let cached = int(total["cached_input_tokens"])
        let now = [int(total["input_tokens"]) - cached, int(total["output_tokens"]), cached]
        let before = file.totals ?? [0, 0, 0]
        file.totals = now
        let delta = zip(now, before).map { $0 - $1 }
        // The same totals repeat when only the rate limits changed.
        guard delta.allSatisfy({ $0 >= 0 }), delta.contains(where: { $0 > 0 }) else { return nil }
        return UsageDelta(provider: codex, model: file.model ?? "", cwd: cwd, date: date,
                          input: delta[0], output: delta[1], cached: delta[2])
    }

    private static func object(_ line: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: line)) as? [String: Any]
    }

    private static func int(_ value: Any?) -> Int {
        (value as? NSNumber)?.intValue ?? 0
    }

    private static func parseDate(_ text: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: text) ?? ISO8601DateFormatter().date(from: text)
    }
}

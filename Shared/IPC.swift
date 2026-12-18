import Foundation

/// One request line from the CLI to the app over the Unix socket.
nonisolated struct Request: Codable {
    enum Command: String, Codable { case status, start, stop, heartbeat, projects, importEntries, usage, entries, edit, add, delete }

    var command: Command
    var task: String?
    var project: String?
    var cwd: String?
    /// "claude" when the request comes from the MCP server or a hook, "manual" otherwise.
    var source: String?
    var entries: [ImportedEntry]?
    var usage: UsageReport?
    /// The Claude Code session the request runs in, so one session's stop can't end another's timer.
    var session: String?
    /// The entry `edit` and `delete` change, by the number `entries` shows.
    var id: Int?
    /// Times for `edit` and `add`: "now", "14:30", "2026-12-14 14:30" or ISO 8601.
    var start: String?
    var end: String?
    /// How many entries `entries` lists.
    var limit: Int?
}

/// Set by Claude Code for every command it runs and for the MCP server it starts.
nonisolated let agentSession = ProcessInfo.processInfo.environment["CLAUDE_CODE_SESSION_ID"]

/// Tokens an agent reports about itself with `timecounter usage`.
nonisolated struct UsageReport: Codable {
    var provider: String
    var model: String?
    var inputTokens: Int?
    var outputTokens: Int?
    /// A single total, for agents that don't split input and output.
    var tokens: Int?
}

/// A finished entry from another time tracker.
nonisolated struct ImportedEntry: Codable {
    var project: String
    var task: String
    /// Folder inside the project; nil puts the task directly in the project.
    var folder: String? = nil
    var start: Date
    var end: Date
    /// Applied only when the project doesn't exist yet.
    var hourlyRate: Decimal?
}

nonisolated struct Response: Codable {
    struct Running: Codable {
        var project: String
        var task: String
        var start: Date
        var source: String
    }

    struct ProjectSummary: Codable {
        var name: String
        var folder: String?
        var tasks: [String]
    }

    var ok: Bool
    var message: String
    var running: Running?
    var projects: [ProjectSummary]?
}

nonisolated struct IPCError: Error, CustomStringConvertible {
    var description: String
}

nonisolated enum IPC {
    static let bundleID = "duca.TimeCounter"

    static let directory: URL = {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "TimeCounter")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    static let socketPath = directory.appending(path: "timecounter.sock").path

    static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    static func send(_ request: Request, path: String = socketPath) throws -> Response {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw IPCError(description: "socket() failed") }
        defer { close(fd) }
        var addr = unixAddress(path)
        let connected = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connected == 0 else { throw IPCError(description: "TimeCounter isn't open") }
        setTimeout(fd, seconds: 5)
        var data = try encoder.encode(request)
        data.append(UInt8(ascii: "\n"))
        writeAll(fd, data)
        guard let reply = readMessage(fd) else { throw IPCError(description: "No reply from TimeCounter") }
        return try decoder.decode(Response.self, from: reply)
    }
}

nonisolated func unixAddress(_ path: String) -> sockaddr_un {
    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    withUnsafeMutableBytes(of: &addr.sun_path) { dest in
        let bytes = Array(path.utf8.prefix(dest.count - 1))
        dest.copyBytes(from: bytes)
    }
    return addr
}

nonisolated func setTimeout(_ fd: Int32, seconds: Int) {
    var tv = timeval(tv_sec: seconds, tv_usec: 0)
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
}

/// Reads until a newline or EOF. Returns nil when nothing arrived.
nonisolated func readMessage(_ fd: Int32, limit: Int = 1 << 20) -> Data? {
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 4096)
    while data.count < limit {
        let n = read(fd, &buffer, buffer.count)
        guard n > 0 else { break }
        data.append(contentsOf: buffer[0..<n])
        if buffer[0..<n].contains(UInt8(ascii: "\n")) { break }
    }
    return data.isEmpty ? nil : data
}

nonisolated func writeAll(_ fd: Int32, _ data: Data) {
    data.withUnsafeBytes { raw in
        var offset = 0
        while offset < raw.count {
            let n = write(fd, raw.baseAddress! + offset, raw.count - offset)
            guard n > 0 else { return }
            offset += n
        }
    }
}

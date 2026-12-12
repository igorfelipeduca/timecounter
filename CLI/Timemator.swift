import Foundation

/// Reads finished sessions from Timemator's Core Data store. Each task's top-level folder becomes the project
/// and the folder right above the task (a billing period, for example) becomes its folder.
enum Timemator {
    static let defaultStore = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appending(path: "com.catforce.timemator-setapp/Data/timemator.storedata")

    private static let query = """
        WITH RECURSIVE up(task, node, parent) AS (
            SELECT Z_PK, Z_PK, ZPARENT FROM ZNODE
            UNION ALL
            SELECT up.task, n.Z_PK, n.ZPARENT FROM up JOIN ZNODE n ON n.Z_PK = up.parent
        )
        SELECT coalesce(root.ZNAME, '') AS project, coalesce(t.ZNAME, '') AS task,
               CASE WHEN t.ZPARENT <> root.Z_PK THEN parent.ZNAME END AS folder,
               s.ZBEGIN + 978307200 AS start, s.ZEND + 978307200 AS "end",
               CASE WHEN root.ZHOURLYRATEISSET = 1 THEN root.ZHOURLYRATE END AS rate
        FROM ZSESSION s
        JOIN ZNODE t ON t.Z_PK = s.ZTASK
        JOIN up ON up.task = t.Z_PK AND up.parent IS NULL
        JOIN ZNODE root ON root.Z_PK = up.node
        LEFT JOIN ZNODE parent ON parent.Z_PK = t.ZPARENT
        WHERE s.ZEND IS NOT NULL
        ORDER BY s.ZBEGIN
        """

    private struct Row: Decodable {
        var project: String
        var task: String
        var folder: String?
        var start: Double
        var end: Double
        var rate: Double?
    }

    /// Queries a copy of the store (with its WAL), so Timemator's own files are only read.
    static func entries(store: URL) throws -> [ImportedEntry] {
        let files = FileManager.default
        guard files.fileExists(atPath: store.path) else {
            throw IPCError(description: "Couldn't find the Timemator database at \(store.path)")
        }
        let copy = files.temporaryDirectory.appending(path: "timecounter-import-\(UUID().uuidString)")
        try files.createDirectory(at: copy, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: copy) }
        let database = copy.appending(path: "timemator.storedata")
        for suffix in ["", "-wal", "-shm"] where files.fileExists(atPath: store.path + suffix) {
            try files.copyItem(atPath: store.path + suffix, toPath: database.path + suffix)
        }

        let sqlite = Process()
        sqlite.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        sqlite.arguments = ["-json", database.path, query]
        let output = Pipe()
        sqlite.standardOutput = output
        try sqlite.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        sqlite.waitUntilExit()
        guard sqlite.terminationStatus == 0 else {
            throw IPCError(description: "Couldn't read the Timemator database at \(store.path)")
        }
        // sqlite3 prints nothing at all when the query has no rows.
        let rows = data.isEmpty ? [] : try JSONDecoder().decode([Row].self, from: data)
        return rows.map {
            ImportedEntry(project: $0.project, task: $0.task, folder: $0.folder,
                          start: Date(timeIntervalSince1970: $0.start), end: Date(timeIntervalSince1970: $0.end),
                          hourlyRate: $0.rate.map { Decimal($0) })
        }
    }
}

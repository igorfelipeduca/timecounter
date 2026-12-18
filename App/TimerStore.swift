import Foundation
import Observation
import SwiftData

/// Owns the timers: the user's own and one per Claude session, which run side by side. The menu bar, the window,
/// the CLI and the Claude hooks all go through it.
@Observable
final class TimerStore {
    let container: ModelContainer
    var context: ModelContext { container.mainContext }
    /// Ticks every second so elapsed times redraw.
    var now = Date.now
    /// Set when the idle auto-pause ended the last entry; cleared by the next start or stop.
    var autoPaused: (task: TaskItem, at: Date)?
    /// Why the CLI socket couldn't open; while set, Claude can't reach the app.
    var serverError: String?
    var idleMinutes: Int {
        didSet { UserDefaults.standard.set(idleMinutes, forKey: "idleMinutes") }
    }

    @ObservationIgnored private var ticker: Timer?
    @ObservationIgnored private var server: CommandServer?
    @ObservationIgnored private var usageTimer: Timer?
    @ObservationIgnored private var readingUsage = false

    init(container: ModelContainer) {
        self.container = container
        let saved = UserDefaults.standard.integer(forKey: "idleMinutes")
        idleMinutes = saved > 0 ? saved : 10
    }

    func startTicking() {
        ticker = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    func startServer(path: String = IPC.socketPath) {
        do {
            server = try CommandServer(path: path) { [weak self] request in
                self?.handle(request) ?? Response(ok: false, message: "TimeCounter is quitting")
            }
            serverError = nil
        } catch {
            serverError = "\(error)"
            NSLog("TimeCounter: couldn't open the CLI socket: \(error)")
        }
    }

    func tick(at date: Date = .now) {
        now = date
        pauseIfIdle(at: date)
    }

    // MARK: - Queries

    /// The newest running entry.
    var running: TimeEntry? {
        var descriptor = FetchDescriptor<TimeEntry>(
            predicate: #Predicate { $0.end == nil },
            sortBy: [SortDescriptor(\.start, order: .reverse)]
        )
        descriptor.fetchLimit = 1
        return try? context.fetch(descriptor).first
    }

    /// Every running entry, newest first.
    var runningEntries: [TimeEntry] {
        let descriptor = FetchDescriptor<TimeEntry>(predicate: #Predicate { $0.end == nil }, sortBy: [SortDescriptor(\.start, order: .reverse)])
        return (try? context.fetch(descriptor)) ?? []
    }

    /// The running entry of a Claude session, or the user's own when `session` is nil.
    func running(for session: String?) -> TimeEntry? {
        runningEntries.first { $0.session == session }
    }

    /// The newest entry, running or finished.
    var latest: TimeEntry? {
        var descriptor = FetchDescriptor<TimeEntry>(sortBy: [SortDescriptor(\.start, order: .reverse)])
        descriptor.fetchLimit = 1
        return try? context.fetch(descriptor).first
    }

    var projects: [Project] {
        (try? context.fetch(FetchDescriptor<Project>(sortBy: [SortDescriptor(\.name)]))) ?? []
    }

    /// The project whose folder contains `path`; the deepest folder wins.
    func project(forFolder path: String) -> Project? {
        let cwd = Self.normalized(path)
        return projects
            .compactMap { project in project.folderPath.map { (project, Self.normalized($0)) } }
            .filter { cwd == $0.1 || cwd.hasPrefix($0.1 + "/") }
            .max { $0.1.count < $1.1.count }?
            .0
    }

    func project(named name: String) -> Project? {
        projects.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }
    }

    private static func normalized(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
    }

    // MARK: - Actions

    /// Stops what the same session (or the user, when nil) was timing and starts `taskName` in `project`. With no name it continues the
    /// project's last task, or creates "General". Named tasks are looked up, and created, in the folder of the
    /// last task used: that's the current billing period.
    @discardableResult
    func start(task taskName: String?, in project: Project, source: EntrySource, at date: Date = .now, session: String? = nil) -> TimeEntry {
        start(task(named: taskName, in: project, folder: project.lastUsedTask?.folder), source: source, at: date, session: session)
    }

    /// With no name, the project's last task or a new "General"; otherwise the task with that name in `folder`, created when missing.
    func task(named taskName: String?, in project: Project, folder: TaskFolder?) -> TaskItem {
        let name = taskName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if name.isEmpty { return project.lastUsedTask ?? makeTask(String(localized: "General"), in: project) }
        return project.taskList.first { $0.folder == folder && $0.name.caseInsensitiveCompare(name) == .orderedSame }
            ?? makeTask(name, in: project, folder: folder)
    }

    @discardableResult
    func start(_ task: TaskItem, source: EntrySource = .manual, at date: Date = .now, session: String? = nil) -> TimeEntry {
        for entry in runningEntries where entry.session == session { entry.end = max(date, entry.start) }
        autoPaused = nil
        let entry = TimeEntry(start: date, source: source, task: task)
        entry.session = session
        if source == .claude { entry.lastActivity = date }
        context.insert(entry)
        save()
        return entry
    }

    func toggle(_ task: TaskItem) {
        let entries = runningEntries.filter { $0.task == task }
        if entries.isEmpty { start(task) } else { entries.forEach { stop($0) } }
    }

    /// Stops `entry`, or every running entry when nil.
    func stop(_ entry: TimeEntry? = nil, at date: Date = .now) {
        for running in entry.map({ [$0] }) ?? runningEntries { running.end = max(date, running.start) }
        autoPaused = nil
        save()
    }

    /// A Claude Code hook fired in `cwd`. Keeps the session's own timer going, wherever it works. A session without
    /// one joins the user's timer when it's on the folder's project (that's the same work), or resumes the session's
    /// last task, or starts the folder's project. Other timers keep running beside it.
    @discardableResult
    func heartbeat(cwd: String, session: String? = nil, at date: Date = .now) -> Response {
        let project = project(forFolder: cwd)
        let joined = running(for: session) ?? running(for: nil).flatMap { project != nil && $0.task?.project == project ? $0 : nil }
        if let joined {
            joined.lastActivity = date
            save()
            return status(for: session)
        }
        if let session, let task = lastEntry(for: session)?.task {
            start(task, source: .claude, at: date, session: session)
            return status(for: session)
        }
        guard let project else {
            return Response(ok: false, message: "The folder \(cwd) isn't linked to any project")
        }
        start(task: nil, in: project, source: .claude, at: date, session: session)
        return status(for: session)
    }

    private func lastEntry(for session: String) -> TimeEntry? {
        var descriptor = FetchDescriptor<TimeEntry>(predicate: #Predicate { $0.session == session }, sortBy: [SortDescriptor(\.start, order: .reverse)])
        descriptor.fetchLimit = 1
        return try? context.fetch(descriptor).first
    }

    /// Ends a Claude-started entry at its last activity once the idle limit passes. An entry that never
    /// saw activity after it started is deleted instead of saved with zero time.
    func pauseIfIdle(at date: Date) {
        let idle = runningEntries.filter { $0.source == .claude && date.timeIntervalSince($0.lastActivity ?? $0.start) > TimeInterval(idleMinutes * 60) }
        guard !idle.isEmpty else { return }
        for entry in idle {
            let last = entry.lastActivity ?? entry.start
            if last > entry.start {
                entry.end = last
            } else {
                context.delete(entry)
            }
            if let task = entry.task { autoPaused = (task, last) }
        }
        save()
    }

    func makeTask(_ name: String, in project: Project, folder: TaskFolder? = nil) -> TaskItem {
        let task = TaskItem(name: name, project: project, folder: folder)
        context.insert(task)
        return task
    }

    func makeFolder(_ name: String, in project: Project) -> TaskFolder {
        let folder = TaskFolder(name: name, project: project)
        context.insert(folder)
        return folder
    }

    func save() {
        do { try context.save() } catch { NSLog("TimeCounter: couldn't save: \(error)") }
    }

    /// Adds finished entries, matching projects, folders and tasks by name (ignoring case). An entry whose task
    /// already has one starting within a second of it is skipped, so importing the same history again adds nothing.
    func importEntries(_ items: [ImportedEntry]) -> Response {
        var projectsByName: [String: Project] = [:]
        var foldersByName: [String: TaskFolder] = [:]
        var tasksByName: [String: TaskItem] = [:]
        var added = 0
        var existing = 0
        for item in items where item.end > item.start {
            let projectKey = item.project.lowercased()
            let project = projectsByName[projectKey] ?? self.project(named: item.project) ?? {
                let created = Project(name: item.project, hourlyRate: item.hourlyRate ?? 0)
                context.insert(created)
                return created
            }()
            projectsByName[projectKey] = project
            var folder: TaskFolder?
            if let folderName = item.folder {
                let folderKey = projectKey + "\n" + folderName.lowercased()
                folder = foldersByName[folderKey]
                    ?? project.folderList.first { $0.name.caseInsensitiveCompare(folderName) == .orderedSame }
                    ?? makeFolder(folderName, in: project)
                foldersByName[folderKey] = folder
            }
            let taskKey = [projectKey, item.folder?.lowercased() ?? "", item.task.lowercased()].joined(separator: "\n")
            let task = tasksByName[taskKey]
                ?? project.taskList.first { $0.folder == folder && $0.name.caseInsensitiveCompare(item.task) == .orderedSame }
                ?? makeTask(item.task, in: project, folder: folder)
            tasksByName[taskKey] = task
            if task.entryList.contains(where: { abs($0.start.timeIntervalSince(item.start)) < 1 }) {
                existing += 1
                continue
            }
            context.insert(TimeEntry(start: item.start, end: item.end, source: .manual, task: task))
            added += 1
        }
        save()
        let imported = "Imported \(added) \(added == 1 ? "entry" : "entries")"
        let skipped = existing == 1 ? ", 1 was already in TimeCounter" : ", \(existing) were already in TimeCounter"
        return Response(ok: true, message: imported + (existing > 0 ? skipped : ""))
    }

    // MARK: - CLI / MCP

    func handle(_ request: Request) -> Response {
        let source = EntrySource(rawValue: request.source ?? "") ?? .manual
        switch request.command {
        case .status:
            return status(for: request.session)
        case .heartbeat:
            return heartbeat(cwd: request.cwd ?? "", session: request.session)
        case .stop:
            guard let current = running(for: request.session) else {
                let others = runningEntries.count
                let who = request.session == nil ? "You had" : "This Claude session had"
                return Response(ok: true, message: others == 0 ? "Nothing was counting"
                    : "\(who) no timer counting; \(others == 1 ? "another timer keeps" : "\(others) other timers keep") running")
            }
            let task = current.task?.name ?? ""
            stop(current)
            return Response(ok: true, message: "Stopped \(task) at \(current.duration(at: .now).short)")
        case .importEntries:
            return importEntries(request.entries ?? [])
        case .usage:
            return reportUsage(request)
        case .projects:
            let list = projects.map { project in
                Response.ProjectSummary(name: project.name, folder: project.folderPath, tasks: project.taskList.map(\.name))
            }
            return Response(ok: true, message: list.isEmpty ? "No projects yet" : "", projects: list)
        case .start, .add:
            let project = request.project.flatMap(project(named:)) ?? request.cwd.flatMap(project(forFolder:))
            guard let project else {
                let names = projects.map(\.name).joined(separator: ", ")
                let what = request.project.map { "There's no project called \($0)" }
                    ?? "The folder \(request.cwd ?? "") isn't linked to any project"
                return Response(ok: false, message: "\(what). Projects: \(names.isEmpty ? "none" : names)")
            }
            if request.command == .add { return add(request, in: project) }
            start(task: request.task, in: project, source: source, session: request.session)
            return status()
        case .entries:
            let project = request.project.flatMap(project(named:))
            if let name = request.project, project == nil { return Response(ok: false, message: "There's no project called \(name)") }
            let all = (try? context.fetch(FetchDescriptor<TimeEntry>(sortBy: [SortDescriptor(\.start, order: .reverse)]))) ?? []
            let shown = all.filter { project == nil || $0.task?.project == project }.prefix(request.limit ?? 10)
            return Response(ok: true, message: shown.isEmpty ? "No entries yet" : shown.map(line).joined(separator: "\n"))
        case .edit:
            return edit(request)
        case .delete:
            guard let entry = request.id.flatMap(entry(number:)) else { return Response(ok: false, message: "There's no entry #\(request.id ?? 0)") }
            let text = line(entry)
            context.delete(entry)
            save()
            return Response(ok: true, message: "Deleted \(text)")
        }
    }

    // MARK: - Editing entries

    /// The entry's row number in the store, which `timecounter entries` shows and `edit` and `delete` take.
    /// shortcut: read from SwiftData's encoded identifier, which isn't documented; the tests fail if its format changes.
    static func number(of entry: TimeEntry) -> Int? {
        guard let data = try? JSONEncoder().encode(entry.persistentModelID),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let key = (json["implementation"] as? [String: Any])?["primaryKey"] as? String else { return nil }
        return Int(key.dropFirst())
    }

    func entry(number: Int) -> TimeEntry? {
        ((try? context.fetch(FetchDescriptor<TimeEntry>())) ?? []).first { Self.number(of: $0) == number }
    }

    static let stamp: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter
    }()

    /// "now", "14:30" on `day`, "2026-12-14 14:30" or ISO 8601, in the Mac's time zone.
    static func time(_ text: String, on day: Date, now: Date = .now) -> Date? {
        let text = text.trimmingCharacters(in: .whitespaces)
        if text.lowercased() == "now" { return now }
        if let date = stamp.date(from: text) ?? (try? Date(text, strategy: .iso8601)) { return date }
        let parts = text.split(separator: ":").compactMap { Int($0) }
        guard parts.count == 2, (0..<24).contains(parts[0]), (0..<60).contains(parts[1]) else { return nil }
        return Calendar.current.date(bySettingHour: parts[0], minute: parts[1], second: 0, of: day)
    }

    /// "#262  2026-12-14 14:59 → 15:24  25min  Visor › Watch app  (claude)"
    func line(_ entry: TimeEntry) -> String {
        let id = Self.number(of: entry).map { "#\($0)" } ?? "#?"
        let start = Self.stamp.string(from: entry.start)
        let end = entry.end.map { end in
            let text = Self.stamp.string(from: end)
            return text.prefix(10) == start.prefix(10) ? String(text.dropFirst(11)) : text
        } ?? "now"
        let task = "\(entry.task?.project?.name ?? "") › \(entry.task?.name ?? "")"
        return "\(id)  \(start) → \(end)  \(entry.duration(at: .now).short)  \(task)  (\(entry.sourceRaw))"
    }

    private func edit(_ request: Request) -> Response {
        guard let entry = request.id.flatMap(entry(number:)) else { return Response(ok: false, message: "There's no entry #\(request.id ?? 0)") }
        var start = entry.start, end = entry.end
        if let text = request.start {
            guard let date = Self.time(text, on: entry.start) else { return badTime(text) }
            start = date
        }
        if let text = request.end {
            guard let date = Self.time(text, on: start) else { return badTime(text) }
            end = date
        }
        guard end.map({ $0 > start }) ?? (start <= .now) else { return Response(ok: false, message: "The end has to be after the start") }
        if request.task != nil || request.project != nil {
            if let name = request.project, project(named: name) == nil { return Response(ok: false, message: "There's no project called \(name)") }
            guard let project = request.project.flatMap(project(named:)) ?? entry.task?.project else {
                return Response(ok: false, message: "Say which project with -p")
            }
            let folder = project == entry.task?.project ? entry.task?.folder : project.lastUsedTask?.folder
            entry.task = task(named: request.task ?? entry.task?.name, in: project, folder: folder)
        }
        entry.start = start
        entry.end = end
        save()
        return Response(ok: true, message: "Changed \(line(entry))")
    }

    private func add(_ request: Request, in project: Project) -> Response {
        guard let startText = request.start, let endText = request.end else { return Response(ok: false, message: "Give the entry a --start and an --end") }
        guard let start = Self.time(startText, on: .now) else { return badTime(startText) }
        guard let end = Self.time(endText, on: start) else { return badTime(endText) }
        guard end > start else { return Response(ok: false, message: "The end has to be after the start") }
        let entry = TimeEntry(start: start, end: end, source: .manual, task: task(named: request.task, in: project, folder: project.lastUsedTask?.folder))
        context.insert(entry)
        save()
        return Response(ok: true, message: "Added \(line(entry))")
    }

    private func badTime(_ text: String) -> Response {
        Response(ok: false, message: "Couldn't read the time \"\(text)\". Use now, 14:30, 2026-12-14 14:30 or ISO 8601")
    }

    /// An agent saying how many tokens it spent. Providers read from their logs are skipped so they count once.
    func reportUsage(_ request: Request) -> Response {
        guard let report = request.usage, !report.provider.trimmingCharacters(in: .whitespaces).isEmpty else {
            return Response(ok: false, message: "Say which AI with --provider")
        }
        let provider = report.provider.trimmingCharacters(in: .whitespaces)
        if let automatic = UsageReader.automatic.first(where: { $0.caseInsensitiveCompare(provider) == .orderedSame || provider.caseInsensitiveCompare($0.components(separatedBy: " ")[0]) == .orderedSame }) {
            return Response(ok: true, message: "TimeCounter already reads \(automatic) usage on its own")
        }
        guard let project = request.project.flatMap(project(named:)) ?? request.cwd.flatMap(project(forFolder:)) else {
            let what = request.project.map { "There's no project called \($0)" }
                ?? "The folder \(request.cwd ?? "") isn't linked to any project"
            return Response(ok: false, message: what)
        }
        let name = provider.prefix(1).uppercased() + provider.dropFirst()
        let delta = UsageDelta(provider: name, model: report.model ?? "", cwd: request.cwd ?? "", date: .now,
                               input: report.inputTokens ?? report.tokens ?? 0, output: report.outputTokens ?? 0)
        addUsage([delta], to: project)
        let tokens = delta.input + delta.output
        return Response(ok: true, message: tokens > 0
            ? "Noted \(tokens.formatted(.number.locale(Locale(identifier: "en_US")))) \(name) tokens in \(project.name)"
            : "Noted that \(name) worked in \(project.name)")
    }

    // MARK: - AI usage

    static var usageStateURL: URL { IPC.directory.appending(path: "usage-scan.json") }

    /// Reads new token usage from the Claude Code and Codex logs now and every two minutes.
    func startReadingUsage() {
        readUsage()
        usageTimer = Timer.scheduledTimer(withTimeInterval: 120, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.readUsage() }
        }
    }

    func readUsage() {
        guard !readingUsage else { return }
        readingUsage = true
        let url = Self.usageStateURL
        Task {
            let (deltas, state) = await Task.detached {
                var state = (try? JSONDecoder().decode(UsageScanState.self, from: Data(contentsOf: url))) ?? UsageScanState()
                return (UsageReader.scan(&state), state)
            }.value
            addUsage(deltas)
            attachUnlinkedUsage()
            // Written after the tokens are saved, so a crash in between reads them again instead of losing them.
            if let data = try? JSONEncoder().encode(state) { try? data.write(to: url, options: .atomic) }
            readingUsage = false
        }
    }

    private struct UsageKey: Hashable {
        var provider: String
        var model: String
        var day: Date
        var folder: String
        var project: PersistentIdentifier?
    }

    /// Adds tokens to the day's row for each provider, model and folder. Without `fixed`, the project is the
    /// one whose folder holds the log's folder, or none yet.
    func addUsage(_ deltas: [UsageDelta], to fixed: Project? = nil) {
        guard !deltas.isEmpty else { return }
        var rows: [UsageKey: AIUsage] = [:]
        for row in (try? context.fetch(FetchDescriptor<AIUsage>())) ?? [] {
            rows[UsageKey(provider: row.provider, model: row.model, day: row.day, folder: row.folder, project: row.project?.persistentModelID)] = row
        }
        var byFolder: [String: Project?] = [:]
        for delta in deltas {
            let target: Project?
            if let fixed {
                target = fixed
            } else if let known = byFolder[delta.cwd] {
                target = known
            } else {
                target = self.project(forFolder: delta.cwd)
                byFolder[delta.cwd] = .some(target)
            }
            let day = Calendar.current.startOfDay(for: delta.date)
            let key = UsageKey(provider: delta.provider, model: delta.model, day: day, folder: delta.cwd, project: target?.persistentModelID)
            let row: AIUsage
            if let existing = rows[key] {
                row = existing
            } else {
                row = AIUsage(provider: delta.provider, model: delta.model, day: day, folder: delta.cwd, project: target)
                context.insert(row)
                rows[key] = row
            }
            row.inputTokens += delta.input
            row.outputTokens += delta.output
            row.cachedTokens += delta.cached
        }
        save()
    }

    /// Gives usage that ran in a folder no project had to the project that holds that folder now.
    func attachUnlinkedUsage() {
        let unlinked = (try? context.fetch(FetchDescriptor<AIUsage>(predicate: #Predicate { $0.project == nil }))) ?? []
        guard !unlinked.isEmpty else { return }
        var changed = false
        for row in unlinked {
            guard let project = project(forFolder: row.folder) else { continue }
            row.project = project
            changed = true
        }
        if changed { save() }
    }

    /// The timer of `session` (the user's own when nil) first, then every other timer running beside it.
    func status(for session: String? = nil) -> Response {
        let all = runningEntries
        guard !all.isEmpty else { return Response(ok: true, message: "Nothing counting right now") }
        let own = all.first { $0.session == session }
        func describe(_ entry: TimeEntry) -> String {
            "\(entry.task?.name ?? "") (\(entry.task?.project?.name ?? "")) for \(entry.duration(at: .now).short)"
        }
        var lines = [own.map { "Counting \(describe($0))" } ?? "Nothing counting for \(session == nil ? "you" : "this Claude session")"]
        for other in all where other !== own {
            lines.append("Also counting \(describe(other)), \(other.session == nil ? "started by the user" : "from a Claude session")")
        }
        return Response(ok: true, message: lines.joined(separator: "\n"), running: own.map(summary))
    }

    private func summary(_ entry: TimeEntry) -> Response.Running {
        Response.Running(
            project: entry.task?.project?.name ?? "",
            task: entry.task?.name ?? "",
            start: entry.start,
            source: entry.sourceRaw
        )
    }
}

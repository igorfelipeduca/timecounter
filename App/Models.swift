import Foundation
import SwiftData

// CloudKit sync requires every attribute to have a default and every relationship to be optional.

let timeCounterSchema = Schema([Project.self, TaskFolder.self, TaskItem.self, TimeEntry.self])

@Model
final class Project {
    var name: String = ""
    var colorName: String = "blue"
    var hourlyRate: Decimal = 0
    /// Folder where Claude Code works on this project; hooks match the session's cwd against it.
    var folderPath: String?
    var createdAt: Date = Date.now
    @Relationship(deleteRule: .cascade, inverse: \TaskItem.project) var tasks: [TaskItem]? = []
    @Relationship(deleteRule: .cascade, inverse: \TaskFolder.project) var folders: [TaskFolder]? = []

    init(name: String, colorName: String = "blue", hourlyRate: Decimal = 0, folderPath: String? = nil) {
        self.name = name
        self.colorName = colorName
        self.hourlyRate = hourlyRate
        self.folderPath = folderPath
    }

    var taskList: [TaskItem] {
        (tasks ?? []).sorted { ($0.lastStart ?? $0.createdAt) > ($1.lastStart ?? $1.createdAt) }
    }

    /// Newest activity first, so the current billing period is on top.
    var folderList: [TaskFolder] {
        (folders ?? []).sorted { $0.sortDate > $1.sortDate }
    }

    /// Tasks that sit directly in the project, outside any folder.
    var looseTasks: [TaskItem] {
        taskList.filter { $0.folder == nil }
    }

    var lastUsedTask: TaskItem? {
        (tasks ?? []).filter { $0.lastStart != nil }.max { $0.lastStart! < $1.lastStart! }
    }

    func total(at now: Date) -> TimeInterval {
        (tasks ?? []).reduce(0) { $0 + $1.total(at: now) }
    }
}

/// A group of tasks inside a project, like a billing period ("Novembro de 2026").
@Model
final class TaskFolder {
    var name: String = ""
    var createdAt: Date = Date.now
    var project: Project?
    /// nil paints the folder in its project's colour.
    var colorName: String?
    /// nil bills the folder's tasks at the project's rate.
    var hourlyRate: Decimal?
    var isBillable: Bool = true
    @Relationship(deleteRule: .cascade, inverse: \TaskItem.folder) var tasks: [TaskItem]? = []

    init(name: String, project: Project) {
        self.name = name
        self.project = project
    }

    var taskList: [TaskItem] {
        (tasks ?? []).sorted { ($0.lastStart ?? $0.createdAt) > ($1.lastStart ?? $1.createdAt) }
    }

    var sortDate: Date {
        (tasks ?? []).compactMap(\.lastStart).max() ?? createdAt
    }

    var shownColorName: String {
        colorName ?? project?.colorName ?? "blue"
    }

    /// Tasks keep their own project link, so they move with the folder.
    func move(to target: Project) {
        project = target
        tasks?.forEach { $0.project = target }
    }

    func total(at now: Date) -> TimeInterval {
        (tasks ?? []).reduce(0) { $0 + $1.total(at: now) }
    }
}

@Model
final class TaskItem {
    var name: String = ""
    var createdAt: Date = Date.now
    var project: Project?
    var folder: TaskFolder?
    @Relationship(deleteRule: .cascade, inverse: \TimeEntry.task) var entries: [TimeEntry]? = []

    init(name: String, project: Project, folder: TaskFolder? = nil) {
        self.name = name
        self.project = project
        self.folder = folder
    }

    var entryList: [TimeEntry] {
        (entries ?? []).sorted { $0.start > $1.start }
    }

    var lastStart: Date? {
        entries?.map(\.start).max()
    }

    var isRunning: Bool {
        entries?.contains { $0.end == nil } ?? false
    }

    var colorName: String {
        folder?.shownColorName ?? project?.colorName ?? "blue"
    }

    /// The folder's rate overrides the project's, and a non-billable folder earns nothing.
    var hourlyRate: Decimal {
        guard folder?.isBillable ?? true else { return 0 }
        return folder?.hourlyRate ?? project?.hourlyRate ?? 0
    }

    func total(at now: Date) -> TimeInterval {
        (entries ?? []).reduce(0) { $0 + $1.duration(at: now) }
    }
}

enum EntrySource: String {
    case manual, claude
}

@Model
final class TimeEntry {
    var start: Date = Date.now
    /// nil while the timer is running.
    var end: Date?
    var sourceRaw: String = EntrySource.manual.rawValue
    /// Last heartbeat from a Claude Code hook; the idle auto-pause ends the entry here.
    var lastActivity: Date?
    var task: TaskItem?

    init(start: Date, end: Date? = nil, source: EntrySource, task: TaskItem) {
        self.start = start
        self.end = end
        self.sourceRaw = source.rawValue
        self.task = task
    }

    var source: EntrySource {
        EntrySource(rawValue: sourceRaw) ?? .manual
    }

    func duration(at now: Date) -> TimeInterval {
        max(0, (end ?? now).timeIntervalSince(start))
    }

    /// nil when the task has no rate, so screens show only the time.
    func amount(at now: Date) -> Decimal? {
        guard let rate = task?.hourlyRate, rate > 0 else { return nil }
        return Decimal(duration(at: now) / 3600) * rate
    }
}

extension Sequence where Element == TimeEntry {
    /// nil when no entry has a rate, so totals show only hours.
    func amount(at now: Date) -> Decimal? {
        let amounts = compactMap { $0.amount(at: now) }
        return amounts.isEmpty ? nil : amounts.reduce(0, +)
    }
}

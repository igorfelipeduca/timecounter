import Foundation
import SwiftData

enum ReportScale: String, CaseIterable, Identifiable {
    case day, week, month, year, custom

    var id: Self { self }

    var title: String {
        switch self {
        case .day: String(localized: "Day")
        case .week: String(localized: "Week")
        case .month: String(localized: "Month")
        case .year: String(localized: "Year")
        case .custom: String(localized: "Custom")
        }
    }

    /// What ‹ and › step by.
    var component: Calendar.Component {
        switch self {
        case .day, .custom: .day
        case .week: .weekOfYear
        case .month: .month
        case .year: .year
        }
    }

    /// The period around `anchor`, or the custom days with both ends included.
    func interval(anchor: Date, custom: ClosedRange<Date>, calendar: Calendar = .current) -> DateInterval {
        guard self == .custom else { return calendar.dateInterval(of: component, for: anchor)! }
        let start = calendar.startOfDay(for: custom.lowerBound)
        let end = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: custom.upperBound))!
        return DateInterval(start: start, end: max(end, start))
    }

    /// One bar per hour of a day, per day of a week or month, per month of a year or of a custom period over two months.
    func bar(for interval: DateInterval) -> Calendar.Component {
        switch self {
        case .day: .hour
        case .year: .month
        case .custom: interval.duration > 62 * 86_400 ? .month : .day
        case .week, .month: .day
        }
    }
}

/// Hours and money per project and task in a period. An entry counts in the period where it started.
struct Report {
    struct TaskLine: Identifiable {
        let id: String
        let name: String
        let seconds: TimeInterval
    }

    struct ProjectLine: Identifiable {
        let id: String
        let name: String
        let colorName: String
        let seconds: TimeInterval
        /// The part of `seconds` that ran alongside other timers.
        let parallelSeconds: TimeInterval
        /// nil when the project has no hourly rate.
        let amount: Decimal?
        let tasks: [TaskLine]
    }

    let interval: DateInterval
    let projects: [ProjectLine]
    let entries: [TimeEntry]
    /// The running entry, when it falls inside the period; its time counts up to `now`.
    let running: TimeEntry?
    /// Time when at least one of the entries ran: less than `seconds` when timers ran side by side.
    let clockSeconds: TimeInterval
    /// Seconds each entry ran alongside another timer.
    let parallel: [PersistentIdentifier: TimeInterval]

    var seconds: TimeInterval { projects.reduce(0) { $0 + $1.seconds } }
    var amount: Decimal { projects.reduce(0) { $0 + ($1.amount ?? 0) } }

    /// `alongside` are the entries parallel time is measured against, so a report filtered to one project still
    /// sees the timers of the others; it defaults to `all`.
    init(entries all: [TimeEntry], interval: DateInterval, now: Date, alongside: [TimeEntry]? = nil) {
        self.interval = interval
        // shortcut: an entry that crosses the period's end counts whole in the period where it started.
        let entries = all.filter { interval.start <= $0.start && $0.start < interval.end && $0.task?.project != nil }
            .sorted { $0.start < $1.start }
        self.entries = entries
        running = entries.first { $0.end == nil }
        let span = { (entry: TimeEntry) in DateInterval(start: entry.start, end: max(entry.start, entry.end ?? now)) }
        let context = alongside ?? all
        let parallel = Dictionary(uniqueKeysWithValues: zip(context.map(\.persistentModelID), Self.overlap(context.map(span)).each))
        self.parallel = parallel
        clockSeconds = Self.overlap(entries.map(span)).clock

        let byProject = Dictionary(grouping: entries) { $0.task!.project!.persistentModelID }
        projects = byProject.values.map { projectEntries in
            let project = projectEntries[0].task!.project!
            let seconds = projectEntries.reduce(0) { $0 + $1.duration(at: now) }
            let byTask = Dictionary(grouping: projectEntries) { $0.task!.persistentModelID }
            let tasks = byTask.values.map { taskEntries in
                TaskLine(
                    id: "\(taskEntries[0].task!.persistentModelID.hashValue)",
                    name: taskEntries[0].task!.name,
                    seconds: taskEntries.reduce(0) { $0 + $1.duration(at: now) }
                )
            }
            return ProjectLine(
                id: "\(project.persistentModelID.hashValue)",
                name: project.name,
                colorName: project.colorName,
                seconds: seconds,
                parallelSeconds: projectEntries.reduce(0) { $0 + (parallel[$1.persistentModelID] ?? 0) },
                amount: projectEntries.amount(at: now),
                tasks: tasks.sorted { $0.seconds > $1.seconds }
            )
        }
        .sorted { $0.seconds > $1.seconds }
    }

    /// For each span, the time it shared with at least one other; and the time covered by any of them.
    static func overlap(_ spans: [DateInterval]) -> (each: [TimeInterval], clock: TimeInterval) {
        let events = spans.indices.flatMap { [(spans[$0].start, $0, true), (spans[$0].end, $0, false)] }.sorted { $0.0 < $1.0 }
        var each = [TimeInterval](repeating: 0, count: spans.count), clock: TimeInterval = 0
        var active = Set<Int>(), last: Date?
        for (time, index, opens) in events {
            if let last, !active.isEmpty {
                let length = time.timeIntervalSince(last)
                clock += length
                if active.count > 1 { active.forEach { each[$0] += length } }
            }
            if opens { active.insert(index) } else { active.remove(index) }
            last = time
        }
        return (each, clock)
    }

    /// Numbers in the app's language, and semicolons between fields where the decimal mark is a comma, so
    /// Numbers and Excel open the file directly in that language.
    func csv(now: Date) -> String {
        let decimal = Decimal.FormatStyle.number.precision(.fractionLength(2)).grouping(.never).locale(appLocale)
        let separator = appLocale.decimalSeparator == "," ? ";" : ","
        let header = [
            String(localized: "Date"), String(localized: "Start time"), String(localized: "End time"),
            String(localized: "Project"), String(localized: "Task"), String(localized: "Hours"),
            String(localized: "Amount (\(Currency.symbol()))"), String(localized: "Hours in parallel"),
        ]
        var lines = [header.map { Self.csvField($0, separator: separator) }.joined(separator: separator)]
        for entry in entries {
            let project = entry.task?.project
            let seconds = entry.duration(at: now)
            let hours = Decimal(seconds / 3600)
            let value = entry.amount(at: now)?.formatted(decimal) ?? ""
            lines.append([
                entry.start.formatted(.dateTime.day(.twoDigits).month(.twoDigits).year().locale(appLocale)),
                entry.start.timeLabel,
                entry.end?.timeLabel ?? "",
                project?.name ?? "",
                entry.task?.name ?? "",
                hours.formatted(decimal),
                value,
                Decimal((parallel[entry.persistentModelID] ?? 0) / 3600).formatted(decimal),
            ].map { Self.csvField($0, separator: separator) }.joined(separator: separator))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// Task names can come from Claude, so a leading `= + - @` gets a `'` and a spreadsheet shows it as text
    /// instead of running it as a formula.
    static func csvField(_ value: String, separator: String = ";") -> String {
        // Scalars, not Characters: "\r\n" is one Character and would slip past both checks.
        let value = value.unicodeScalars.first.map { "=+-@\t\r".unicodeScalars.contains($0) } == true ? "'" + value : value
        guard value.unicodeScalars.contains(where: { (separator + "\"\n\r").unicodeScalars.contains($0) }) else { return value }
        return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"", options: .literal) + "\""
    }
}

/// What the AIs spent in a period, per provider and model. Tokens are input plus output; cache reads and
/// writes are kept apart because they run hundreds of times larger.
struct AISummary {
    struct Model: Identifiable {
        let name: String
        var tokens = 0
        var cached = 0
        var id: String { name }
    }

    struct Provider: Identifiable {
        let name: String
        var input = 0
        var output = 0
        var cached = 0
        var models: [Model] = []
        var id: String { name }
        var tokens: Int { input + output }
    }

    /// Most tokens first.
    let providers: [Provider]
    /// Spent in folders no project claims, so no project's report can show it.
    let unlinkedTokens: Int

    var tokens: Int { providers.reduce(0) { $0 + $1.tokens } }
    var cached: Int { providers.reduce(0) { $0 + $1.cached } }

    /// Usage counts in the period of its day. `project` nil means every project.
    init(usage: [AIUsage], interval: DateInterval, project: Project? = nil) {
        var byName: [String: Provider] = [:]
        var unlinked = 0
        for row in usage where interval.start <= row.day && row.day < interval.end {
            guard let owner = row.project else {
                unlinked += row.inputTokens + row.outputTokens
                continue
            }
            if let project, owner != project { continue }
            var provider = byName[row.provider] ?? Provider(name: row.provider)
            provider.input += row.inputTokens
            provider.output += row.outputTokens
            provider.cached += row.cachedTokens
            if !row.model.isEmpty {
                if let i = provider.models.firstIndex(where: { $0.name == row.model }) {
                    provider.models[i].tokens += row.inputTokens + row.outputTokens
                    provider.models[i].cached += row.cachedTokens
                } else {
                    provider.models.append(Model(name: row.model, tokens: row.inputTokens + row.outputTokens, cached: row.cachedTokens))
                }
            }
            byName[row.provider] = provider
        }
        providers = byName.values
            .map { provider in
                var sorted = provider
                sorted.models.sort { $0.tokens > $1.tokens }
                return sorted
            }
            .sorted { ($0.tokens, $0.cached, $1.name) > ($1.tokens, $1.cached, $0.name) }
        unlinkedTokens = unlinked
    }
}

extension Int {
    /// 2,4 mi · 481 mil · 640
    var compact: String { formatted(.number.notation(.compactName).locale(appLocale)) }
}

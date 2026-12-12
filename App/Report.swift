import Foundation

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
        /// nil when the project has no hourly rate.
        let amount: Decimal?
        let tasks: [TaskLine]
    }

    let interval: DateInterval
    let projects: [ProjectLine]
    let entries: [TimeEntry]
    /// The running entry, when it falls inside the period; its time counts up to `now`.
    let running: TimeEntry?

    var seconds: TimeInterval { projects.reduce(0) { $0 + $1.seconds } }
    var amount: Decimal { projects.reduce(0) { $0 + ($1.amount ?? 0) } }

    init(entries all: [TimeEntry], interval: DateInterval, now: Date) {
        self.interval = interval
        // shortcut: an entry that crosses the period's end counts whole in the period where it started.
        let entries = all.filter { interval.start <= $0.start && $0.start < interval.end && $0.task?.project != nil }
            .sorted { $0.start < $1.start }
        self.entries = entries
        running = entries.first { $0.end == nil }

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
                amount: projectEntries.amount(at: now),
                tasks: tasks.sorted { $0.seconds > $1.seconds }
            )
        }
        .sorted { $0.seconds > $1.seconds }
    }

    /// Numbers in the app's language, and semicolons between fields where the decimal mark is a comma, so
    /// Numbers and Excel open the file directly in that language.
    func csv(now: Date) -> String {
        let decimal = Decimal.FormatStyle.number.precision(.fractionLength(2)).grouping(.never).locale(appLocale)
        let separator = appLocale.decimalSeparator == "," ? ";" : ","
        let header = [
            String(localized: "Date"), String(localized: "Start time"), String(localized: "End time"),
            String(localized: "Project"), String(localized: "Task"), String(localized: "Hours"),
            String(localized: "Amount (\(Currency.symbol()))"),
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

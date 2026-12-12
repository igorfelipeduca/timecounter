import Foundation

enum ReportScale: String, CaseIterable, Identifiable {
    case day, week, month, year, custom

    var id: Self { self }

    var title: String {
        switch self {
        case .day: "Dia"
        case .week: "Semana"
        case .month: "Mês"
        case .year: "Ano"
        case .custom: "Personalizado"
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

    /// Semicolon-separated with decimal commas, the format Numbers and Excel open directly in pt-BR.
    func csv(now: Date) -> String {
        let decimal = Decimal.FormatStyle.number.precision(.fractionLength(2)).grouping(.never).locale(ptBR)
        var lines = ["Data;Início;Fim;Projeto;Tarefa;Horas;Valor (R$)"]
        for entry in entries {
            let project = entry.task?.project
            let seconds = entry.duration(at: now)
            let hours = Decimal(seconds / 3600)
            let value = entry.amount(at: now)?.formatted(decimal) ?? ""
            lines.append([
                entry.start.formatted(.dateTime.day(.twoDigits).month(.twoDigits).year().locale(ptBR)),
                entry.start.timeLabel,
                entry.end?.timeLabel ?? "",
                project?.name ?? "",
                entry.task?.name ?? "",
                hours.formatted(decimal),
                value,
            ].map(Self.csvField).joined(separator: ";"))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// Task names can come from Claude, so a leading `= + - @` gets a `'` and a spreadsheet shows it as text
    /// instead of running it as a formula.
    static func csvField(_ value: String) -> String {
        // Scalars, not Characters: "\r\n" is one Character and would slip past both checks.
        let value = value.unicodeScalars.first.map { "=+-@\t\r".unicodeScalars.contains($0) } == true ? "'" + value : value
        guard value.unicodeScalars.contains(where: { ";\"\n\r".unicodeScalars.contains($0) }) else { return value }
        return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"", options: .literal) + "\""
    }
}

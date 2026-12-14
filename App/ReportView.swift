import Charts
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

/// Reports: a period's bars per day, its entries, and on the right the tasks (which filter the report) and the totals.
struct ReportView: View {
    @Environment(TimerStore.self) private var store
    @Environment(\.modelContext) private var context
    @Query(sort: \TimeEntry.start) private var entries: [TimeEntry]
    @Query(sort: \AIUsage.day) private var usage: [AIUsage]
    @State private var scale: ReportScale
    @State private var anchor: Date
    @State private var customStart: Date
    @State private var customEnd: Date
    @State private var pickingDates = false
    @State private var filter: TreeItem?
    @State private var showMoney = false
    @State private var showInspector = true
    @State private var exportError: String?
    @State private var entryEditor: EntryEditor.Target?
    @State private var deleting: TimeEntry?

    init(scale: ReportScale = .week, anchor: Date = .now, filter: TreeItem? = nil, showMoney: Bool = false) {
        _showMoney = State(initialValue: showMoney)
        _scale = State(initialValue: scale)
        _anchor = State(initialValue: anchor)
        _filter = State(initialValue: filter)
        let calendar = Calendar.current
        _customStart = State(initialValue: calendar.dateInterval(of: .month, for: anchor)?.start ?? anchor)
        _customEnd = State(initialValue: anchor)
    }

    private var calendar: Calendar { .current }

    var body: some View {
        let now = store.now
        let interval = scale.interval(anchor: anchor, custom: customStart...max(customStart, customEnd))
        let periodEntries = entries.filter { interval.start <= $0.start && $0.start < interval.end }
        let report = Report(entries: periodEntries.filter(matchesFilter), interval: interval, now: now, alongside: periodEntries)
        let ai = AISummary(usage: usage, interval: interval, project: filterProject)
        let firstDay = interval.start.formatted(.dateTime.day(.twoDigits).month(.twoDigits).locale(appLocale))
        let lastDay = interval.end.addingTimeInterval(-1).formatted(.dateTime.day(.twoDigits).month(.twoDigits).locale(appLocale))
        let range = "\(firstDay) – \(lastDay)"

        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                PeriodHeader(
                    title: scale.title(interval),
                    canMove: scale != .custom,
                    onPrevious: { move(-1) },
                    onToday: { anchor = .now },
                    onNext: { move(1) }
                ) {
                    if scale == .custom {
                        Button("Change Dates…") { pickingDates = true }
                            .buttonStyle(.glass)
                            .popover(isPresented: $pickingDates, arrowEdge: .bottom) { datePicker }
                    }
                }
                if let filter {
                    HStack(spacing: Theme.Space.s) {
                        Text("Only \(name(of: filter))")
                            .lineLimit(1)
                        Button("Show All") { self.filter = nil }
                            .buttonStyle(.glass)
                            .controlSize(.small)
                    }
                    .font(.zoomed(.subheadline))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, Theme.Space.xl)
                }
                ReportChart(report: report, bar: scale.bar(for: interval), showMoney: showMoney, now: now)
                    .frame(height: Zoom.size(240))
                    .padding(.horizontal, Theme.Space.xl)
                    .padding(.vertical, Theme.Space.l)
                    // A day with many tasks makes the hover tip taller than the chart; it draws over what follows.
                    .zIndex(1)
                Divider()
                if !report.entries.isEmpty || !ai.providers.isEmpty {
                    AIUsageCard(summary: ai, wholeProject: wholeProject, unlinkedTokens: filter == nil ? ai.unlinkedTokens : nil)
                }
                if report.entries.isEmpty {
                    EmptyState(
                        title: "Nothing recorded from \(firstDay) to \(lastDay)",
                        systemImage: "chart.bar.xaxis",
                        message: filter == nil ? "Choose another period at the top." : "Nothing from \(name(of: filter!)) in this period."
                    ) {
                        if scale != .custom {
                            Button("Previous \(scale.title)") { move(-1) }
                                .buttonStyle(.glass)
                        }
                    }
                    .frame(height: Zoom.size(220))
                } else {
                    EntriesList(
                        entries: report.entries,
                        now: now,
                        onEdit: { entryEditor = .edit($0) },
                        onDelete: { entry in
                            if entry.duration(at: now) > 0 { deleting = entry } else { context.delete(entry); store.save() }
                        }
                    )
                    .padding(.bottom, Theme.Space.xl)
                }
            }
        }
        .background(.background)
        .inspector(isPresented: $showInspector) {
            ReportInspector(entries: periodEntries, filtered: report, now: now, filter: $filter, showMoney: $showMoney)
                .inspectorColumnWidth(min: 220, ideal: 250, max: 340)
        }
        .navigationTitle("Reports")
        .zoomedControls()
        .toolbar {
            ToolbarItem(placement: .navigation) {
                ToolbarSegments(options: ReportScale.allCases.map { ($0.title, $0) }, selection: $scale)
            }
            .sharedBackgroundVisibility(.hidden)
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button("Export CSV…") { exportCSV(report, range: range, now: now) }
                    Button("Export PDF…") { exportPDF(report, range: range, now: now) }
                } label: {
                    Label("Export", systemImage: "square.and.arrow.up")
                        .foregroundStyle(.tint)
                        .toolbarMenuCircle()
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .disabled(report.entries.isEmpty)
                .help("Export CSV or PDF")
            }
            .sharedBackgroundVisibility(.hidden)
            ToolbarItem(placement: .primaryAction) {
                Button("Tasks and Summary", systemImage: "sidebar.right") { showInspector.toggle() }
                    .toolbarCircle()
                    .help("Show or hide tasks and summary")
            }
            .sharedBackgroundVisibility(.hidden)
        }
        .onChange(of: scale) { if scale == .custom { pickingDates = true } }
        .sheet(item: $entryEditor) { EntryEditor(target: $0) }
        .confirmationDialog(
            "Delete the \(deleting?.duration(at: now).hm ?? "") entry in \(deleting?.task?.name ?? "")?",
            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })
        ) {
            Button("Delete", role: .destructive) {
                if let deleting { context.delete(deleting); store.save() }
            }
        }
        .alert("Couldn't save the file", isPresented: Binding(get: { exportError != nil }, set: { if !$0 { exportError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(exportError ?? "")
        }
    }

    private var datePicker: some View {
        Form {
            DatePicker("From", selection: $customStart, displayedComponents: .date)
            DatePicker("To", selection: $customEnd, in: customStart..., displayedComponents: .date)
        }
        .padding(Theme.Space.l)
        .frame(width: Zoom.size(280))
    }

    private var filterProject: Project? {
        switch filter {
        case let .project(project): project
        case let .folder(folder): folder.project
        case let .task(task): task.project
        case nil: nil
        }
    }

    /// The project's name when the report is narrowed to one of its folders or tasks, whose AI use isn't counted apart.
    private var wholeProject: String? {
        switch filter {
        case .folder, .task: filterProject?.name
        default: nil
        }
    }

    private func matchesFilter(_ entry: TimeEntry) -> Bool {
        switch filter {
        case let .project(project): entry.task?.project == project
        case let .folder(folder): entry.task?.folder == folder
        case let .task(task): entry.task == task
        case nil: true
        }
    }

    private func name(of item: TreeItem) -> String {
        switch item {
        case let .project(project): project.name
        case let .folder(folder): folder.name
        case let .task(task): task.name
        }
    }

    private func move(_ step: Int) {
        anchor = calendar.date(byAdding: scale.component, value: step, to: anchor) ?? anchor
    }

    private func fileName(_ range: String, _ ext: String) -> String {
        let what = filter.map { " \(name(of: $0))" } ?? ""
        return "TimeCounter\(what) \(range.replacingOccurrences(of: "/", with: "-")).\(ext)"
    }

    private func exportCSV(_ report: Report, range: String, now: Date) {
        // The BOM makes Excel read the accents as UTF-8.
        save(Data(("\u{FEFF}" + report.csv(now: now)).utf8), name: fileName(range, "csv"), type: .commaSeparatedText)
    }

    private func exportPDF(_ report: Report, range: String, now: Date) {
        let title = filter.map { "\(name(of: $0)) · \(range)" } ?? range
        let document = ReportDocument(report: report, range: title, now: now).environment(\.locale, appLocale)
        let renderer = ImageRenderer(content: document)
        let data = NSMutableData()
        // shortcut: the whole report goes on one tall page; split into A4 pages if reports grow past ~3 pages.
        renderer.render { size, draw in
            var box = CGRect(origin: .zero, size: size)
            guard let consumer = CGDataConsumer(data: data),
                  let pdf = CGContext(consumer: consumer, mediaBox: &box, nil) else { return }
            pdf.beginPDFPage(nil)
            draw(pdf)
            pdf.endPDFPage()
            pdf.closePDF()
        }
        save(data as Data, name: fileName(range, "pdf"), type: .pdf)
    }

    private func save(_ data: Data, name: String, type: UTType) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name
        panel.allowedContentTypes = [type]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try data.write(to: url)
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } catch {
            exportError = error.localizedDescription
        }
    }
}

extension ReportScale {
    /// "December 6 – December 12, 2026", with the days in bold.
    func title(_ interval: DateInterval) -> Text {
        let first = interval.start
        let last = interval.end.addingTimeInterval(-1)
        let year = last.formatted(.dateTime.year().locale(appLocale))
        switch self {
        case .day:
            return Self.boldExceptYear(first, .dateTime.weekday(.wide).day().month(.wide).year())
        case .month:
            return Self.boldExceptYear(first, .dateTime.month(.wide).year())
        case .year:
            return Text(year).fontWeight(.bold)
        case .week, .custom:
            return Text("\(Text(first.dayMonth).fontWeight(.bold)) – \(Text(last.dayMonth).fontWeight(.bold)), \(year)")
        }
    }

    /// `date` in the app's language and word order, first letter capitalised, every part but the year in bold.
    private static func boldExceptYear(_ date: Date, _ style: Date.FormatStyle) -> Text {
        var text = date.formatted(style.locale(appLocale).attributed)
        for run in text.runs where run.dateField != nil && run.dateField != .year {
            text[run.range].inlinePresentationIntent = .stronglyEmphasized
        }
        if let first = text.characters.indices.first {
            let range = first..<text.characters.index(after: first)
            let attributes = text[range].runs.first?.attributes ?? AttributeContainer()
            text.replaceSubrange(range, with: AttributedString(String(text.characters[range]).uppercased(), attributes: attributes))
        }
        return Text(text)
    }
}

/// Bars per hour, day or month, stacked by task in its project's colour, with the total on top.
/// Hovering a bar lists its tasks.
struct ReportChart: View {
    let report: Report
    let bar: Calendar.Component
    let showMoney: Bool
    let now: Date

    @State private var hovered: Date?

    struct Segment: Identifiable {
        let id: String
        let bar: Date
        let task: TaskItem
        let seconds: TimeInterval
        let amount: Decimal
    }

    var body: some View {
        let calendar = Calendar.current
        let segments = Dictionary(grouping: report.entries) { entry in
            "\(calendar.dateInterval(of: bar, for: entry.start)!.start.timeIntervalSince1970)|\(entry.task!.persistentModelID.hashValue)"
        }
        .map { key, entries in
            let task = entries[0].task!
            let seconds = entries.reduce(0) { $0 + $1.duration(at: now) }
            return Segment(
                id: key,
                bar: calendar.dateInterval(of: bar, for: entries[0].start)!.start,
                task: task,
                seconds: seconds,
                amount: entries.amount(at: now) ?? 0
            )
        }
        .sorted(by: Self.stackOrder)
        let bars = Dictionary(grouping: segments, by: \.bar)

        Chart {
            ForEach(segments) { segment in
                BarMark(
                    x: .value("Period", segment.bar, unit: bar),
                    y: .value(showMoney ? "Amount" : "Hours", value(segment.seconds, segment.amount)),
                    width: .ratio(Self.barWidth)
                )
                .foregroundStyle(Theme.projectColor(segment.task.colorName))
                .opacity(hovered == nil || hovered == segment.bar ? 1 : 0.5)
            }
            ForEach(bars.keys.sorted(), id: \.self) { start in
                let parts = bars[start]!
                let seconds = parts.reduce(0) { $0 + $1.seconds }
                let amount = parts.reduce(Decimal(0)) { $0 + $1.amount }
                BarMark(x: .value("Period", start, unit: bar), y: .value("Top", 0))
                    .annotation(position: .top, spacing: 4) {
                        if showsTotals {
                            Text(showMoney ? amount.money : seconds.hm)
                                .font(.zoomed(.caption2).weight(.semibold).monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
            }
        }
        .chartXScale(domain: report.interval.start...report.interval.end)
        .chartXSelection(value: Binding(
            get: { hovered },
            set: { hovered = $0.flatMap { calendar.dateInterval(of: bar, for: $0)?.start } }
        ))
        .chartOverlay { proxy in
            // Outside the chart's marks, where Liquid Glass renders like any other floating layer.
            GeometryReader { geometry in
                if let hovered, let parts = bars[hovered], let plot = proxy.plotFrame.map({ geometry[$0] }),
                   let interval = calendar.dateInterval(of: bar, for: hovered),
                   let left = proxy.position(forX: interval.start), let right = proxy.position(forX: interval.end) {
                    let tail = CGSize(width: Zoom.size(8), height: Zoom.size(16))
                    let width = Zoom.size(280) + tail.width
                    let center = plot.minX + (left + right) / 2
                    let reach = (right - left) * Self.barWidth / 2 + Zoom.size(2)
                    // Beside the bar so it never covers it: on the right when it fits, otherwise on the left.
                    let onRight = center + reach + width <= geometry.size.width
                    let x = onRight ? center + reach : max(0, center - reach - width)
                    let total = value(parts.reduce(0) { $0 + $1.seconds }, parts.reduce(Decimal(0)) { $0 + $1.amount })
                    let barTop = plot.minY + (proxy.position(forY: total) ?? plot.height)
                    // The tail sits beside the first row and points at the top of the bar.
                    let y = max(plot.minY, barTop - Theme.Space.m - Zoom.size(14))
                    VStack(alignment: .leading, spacing: Theme.Space.xs) {
                        ForEach(parts.sorted { $0.seconds > $1.seconds }) { part in
                            HStack(spacing: Theme.Space.m) {
                                TaskLabel(task: part.task, font: .zoomed(.subheadline).weight(.semibold))
                                Spacer(minLength: Theme.Space.s)
                                Text(part.amount > 0 ? "\(part.seconds.hm) · \(part.amount.money)" : part.seconds.hm)
                                    .font(.zoomed(.subheadline).monospacedDigit())
                            }
                        }
                    }
                    .padding(Theme.Space.m)
                    .padding(onRight ? .leading : .trailing, tail.width)
                    .frame(width: width)
                    .glassEffect(.regular, in: TipBubble(tailOnLeading: onRight, tailY: barTop - y, tail: tail, cornerRadius: Theme.rowRadius))
                    .offset(x: x, y: y)
                    .allowsHitTesting(false)
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading) { value in
                AxisGridLine()
                AxisValueLabel {
                    if let number = value.as(Double.self) {
                        Text(showMoney ? Decimal(number).money : (number * 3600).hm)
                    }
                }
            }
        }
        .chartXAxis {
            AxisMarks(values: .stride(by: bar, count: strideCount)) { value in
                AxisValueLabel(centered: true) {
                    if let date = value.as(Date.self) {
                        label(date)
                    }
                }
            }
        }
        .accessibilityLabel(showMoney ? "Chart of the period's amounts" : "Chart of the period's hours")
    }

    /// Totals fit on top of the bars of a week (7 days) or a year (12 months), not of a month's 30 days.
    private var showsTotals: Bool {
        switch bar {
        case .day: report.interval.duration <= 8 * 86_400
        case .month: report.interval.duration <= 370 * 86_400
        default: false
        }
    }

    private var strideCount: Int {
        switch bar {
        case .hour: 3
        case .day: report.interval.duration > 8 * 86_400 ? 5 : 1
        default: 1
        }
    }

    /// Share of each period's width that its bar fills.
    private static let barWidth = 2.0 / 3

    /// Same stacking order on every launch, so a project keeps its place in the bar.
    private static func stackOrder(_ a: Segment, _ b: Segment) -> Bool {
        let left: (Date, String, String) = (a.bar, a.task.project?.name ?? "", a.task.name)
        let right: (Date, String, String) = (b.bar, b.task.project?.name ?? "", b.task.name)
        return left < right
    }

    private func value(_ seconds: TimeInterval, _ amount: Decimal) -> Double {
        showMoney ? NSDecimalNumber(decimal: amount).doubleValue : seconds / 3600
    }

    @ViewBuilder private func label(_ date: Date) -> some View {
        switch bar {
        case .hour:
            Text(date.formatted(.dateTime.hour().locale(appLocale)))
        case .month:
            Text(date.formatted(.dateTime.month(.abbreviated).locale(appLocale)).replacingOccurrences(of: ".", with: "").uppercased())
        default:
            if report.interval.duration <= 8 * 86_400 {
                VStack(spacing: 0) {
                    Text(date.formatted(.dateTime.weekday(.abbreviated).locale(appLocale)).replacingOccurrences(of: ".", with: "").uppercased())
                        .fontWeight(.semibold)
                    Text(date.formatted(.dateTime.day(.twoDigits).month(.twoDigits).locale(appLocale)))
                }
            } else {
                Text(date.formatted(.dateTime.day().locale(appLocale)))
            }
        }
    }
}

/// The hover tip's outline: a rounded rectangle with a tail on one side pointing at `tailY`,
/// drawn as one path so the glass edge runs around the tail too.
nonisolated private struct TipBubble: Shape {
    let tailOnLeading: Bool
    let tailY: CGFloat
    let tail: CGSize
    let cornerRadius: CGFloat

    func path(in rect: CGRect) -> Path {
        let body = CGRect(x: tailOnLeading ? rect.minX + tail.width : rect.minX, y: rect.minY,
                          width: rect.width - tail.width, height: rect.height)
        let radius = min(cornerRadius, body.height / 2)
        let half = tail.height / 2
        // Kept off the rounded corners.
        let y = max(body.minY + radius + half, min(tailY, body.maxY - radius - half))
        var path = Path()
        path.move(to: CGPoint(x: body.midX, y: body.minY))
        path.addArc(tangent1End: CGPoint(x: body.maxX, y: body.minY), tangent2End: CGPoint(x: body.maxX, y: body.maxY), radius: radius)
        if !tailOnLeading {
            path.addLine(to: CGPoint(x: body.maxX, y: y - half))
            path.addLine(to: CGPoint(x: rect.maxX, y: y))
            path.addLine(to: CGPoint(x: body.maxX, y: y + half))
        }
        path.addArc(tangent1End: CGPoint(x: body.maxX, y: body.maxY), tangent2End: CGPoint(x: body.minX, y: body.maxY), radius: radius)
        path.addArc(tangent1End: CGPoint(x: body.minX, y: body.maxY), tangent2End: CGPoint(x: body.minX, y: body.minY), radius: radius)
        if tailOnLeading {
            path.addLine(to: CGPoint(x: body.minX, y: y + half))
            path.addLine(to: CGPoint(x: rect.minX, y: y))
            path.addLine(to: CGPoint(x: body.minX, y: y - half))
        }
        path.addArc(tangent1End: CGPoint(x: body.minX, y: body.minY), tangent2End: CGPoint(x: body.maxX, y: body.minY), radius: radius)
        path.closeSubpath()
        return path
    }
}

/// Right column of Reports: hours or amounts, the period's tasks (clicking one filters the report) and the summary.
struct ReportInspector: View {
    let entries: [TimeEntry]
    let filtered: Report
    let now: Date
    @Binding var filter: TreeItem?
    @Binding var showMoney: Bool

    struct Node: Identifiable {
        let id: TreeItem
        let name: String
        let colorName: String
        let seconds: TimeInterval
        let amount: Decimal?
        var children: [Node]?
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Spacer()
                Picker("Show", selection: $showMoney) {
                    Image(systemName: "clock").tag(false).accessibilityLabel("Hours")
                    Image(systemName: Currency.systemImage).tag(true).accessibilityLabel("Amount")
                }
                .pickerStyle(.segmented)
                .buttonBorderShape(.capsule)
                .labelsHidden()
                .fixedSize()
                .help("Show hours or amount")
            }
            .padding(Theme.Space.m)
            Text("Tasks")
                .font(.zoomed(.caption).weight(.semibold))
                .textCase(.uppercase)
                .foregroundStyle(.secondary)
                .padding(.horizontal, Theme.Space.l)
            List(selection: $filter) {
                ForEach(nodes) { NodeRow(node: $0, showMoney: showMoney) }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
            Divider()
            VStack(alignment: .trailing, spacing: 2) {
                Text("Summary")
                    .font(.zoomed(.caption).weight(.semibold))
                    .textCase(.uppercase)
                    .foregroundStyle(.secondary)
                PeriodTotal(amount: filtered.projects.contains { $0.amount != nil } ? filtered.amount : nil, seconds: filtered.seconds)
                if filtered.seconds - filtered.clockSeconds >= 60 {
                    Text("Clock time \(filtered.clockSeconds.hm)")
                        .font(.zoomed(.subheadline).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .help("Timers ran side by side, so the hours add up to more than the time on the clock")
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(Theme.Space.l)
        }
    }

    /// Starts expanded so every folder and task shows without a click.
    private struct NodeRow: View {
        let node: Node
        let showMoney: Bool
        @State private var expanded = true

        var body: some View {
            if let children = node.children {
                DisclosureGroup(isExpanded: $expanded) {
                    ForEach(children) { NodeRow(node: $0, showMoney: showMoney) }
                } label: {
                    label
                }
            } else {
                label
            }
        }

        private var label: some View {
            HStack(spacing: Theme.Space.s) {
                Capsule()
                    .fill(Theme.projectColor(node.colorName))
                    .frame(width: 3, height: 14)
                Text(node.name)
                    .lineLimit(1)
                    .help(node.name)
                Spacer(minLength: Theme.Space.s)
                Text(showMoney ? (node.amount?.money ?? "—") : node.seconds.hm)
                    .font(.zoomed(.subheadline).monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .tag(node.id)
        }
    }

    private var nodes: [Node] {
        let byProject = Dictionary(grouping: entries.filter { $0.task?.project != nil }) { $0.task!.project! }
        return byProject.map { project, projectEntries in
            let byFolder = Dictionary(grouping: projectEntries.filter { $0.task?.folder != nil }) { $0.task!.folder! }
            let folders = byFolder.map { folder, folderEntries in
                node(.folder(folder), folder.name, folder.shownColorName, folderEntries, children: taskNodes(folderEntries))
            }
            let loose = taskNodes(projectEntries.filter { $0.task?.folder == nil })
            return node(.project(project), project.name, project.colorName, projectEntries, children: folders.sorted { $0.seconds > $1.seconds } + loose)
        }
        .sorted { $0.seconds > $1.seconds }
    }

    private func taskNodes(_ entries: [TimeEntry]) -> [Node] {
        Dictionary(grouping: entries) { $0.task! }
            .map { task, taskEntries in node(.task(task), task.name, task.colorName, taskEntries, children: nil) }
            .sorted { $0.seconds > $1.seconds }
    }

    private func node(_ id: TreeItem, _ name: String, _ colorName: String, _ entries: [TimeEntry], children: [Node]?) -> Node {
        let seconds = entries.reduce(0) { $0 + $1.duration(at: now) }
        return Node(
            id: id,
            name: name,
            colorName: colorName,
            seconds: seconds,
            amount: entries.amount(at: now),
            children: children?.isEmpty == true ? nil : children
        )
    }
}

/// Plain table (no glass) so it reads well on screen and prints the same in the PDF.
struct ReportTable: View {
    let report: Report
    /// The PDF passes 1 so the export doesn't follow the window's zoom.
    var scale = Zoom.shared.scale

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: Theme.Space.l, verticalSpacing: Theme.Space.s) {
            GridRow {
                Text("Project and tasks")
                Text("Hours").gridColumnAlignment(.trailing)
                Text("Amount").gridColumnAlignment(.trailing)
            }
            .font(.zoomed(.caption, scale: scale))
            .foregroundStyle(.secondary)
            Divider()
            ForEach(report.projects) { project in
                GridRow {
                    HStack(spacing: Theme.Space.s) {
                        ProjectDot(colorName: project.colorName)
                        Text(project.name).fontWeight(.semibold).lineLimit(2)
                    }
                    VStack(alignment: .trailing, spacing: 0) {
                        Text(project.seconds.short).monospacedDigit().fontWeight(.semibold)
                        if project.parallelSeconds >= 60 {
                            Text("\(project.parallelSeconds.short) in parallel")
                                .font(.zoomed(.caption, scale: scale))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }
                    Text(project.amount?.money ?? "—").monospacedDigit().fontWeight(.semibold)
                }
                ForEach(project.tasks) { task in
                    GridRow {
                        Text(task.name).foregroundStyle(.secondary).lineLimit(2).padding(.leading, Theme.Space.l)
                        Text(task.seconds.short).monospacedDigit().foregroundStyle(.secondary)
                        Text("")
                    }
                }
                Divider()
            }
            GridRow {
                Text("Total").fontWeight(.bold)
                Text(report.seconds.short).monospacedDigit().fontWeight(.bold)
                Text(report.amount.money).monospacedDigit().fontWeight(.bold)
            }
            if report.seconds - report.clockSeconds >= 60 {
                GridRow {
                    Text("Clock time").foregroundStyle(.secondary)
                    Text(report.clockSeconds.short).monospacedDigit().foregroundStyle(.secondary)
                    Text("")
                }
            }
        }
        .font(.zoomed(.body, scale: scale))
    }
}

/// The exported PDF: always light, A4 width.
struct ReportDocument: View {
    let report: Report
    let range: String
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.l) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Hours report").font(.title.weight(.bold))
                Text(range).foregroundStyle(.secondary)
            }
            ReportTable(report: report, scale: 1)
            Text("Generated by TimeCounter on \(now.formatted(.dateTime.day(.twoDigits).month(.twoDigits).year().hour().minute().locale(appLocale)))")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(40)
        .frame(width: 595, alignment: .leading)
        .background(.white)
        .environment(\.colorScheme, .light)
    }
}

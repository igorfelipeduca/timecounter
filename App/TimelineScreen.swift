import SwiftData
import SwiftUI

/// Linha do tempo: a day or a week as a calendar, one block per entry in its project's colour.
/// An entry that crosses midnight is drawn on both days but, as everywhere else, counts on the day it started.
struct TimelineScreen: View {
    enum Scale: Hashable {
        case day, week
    }

    @Environment(TimerStore.self) private var store
    @Environment(\.modelContext) private var context
    @Query(sort: \TimeEntry.start) private var entries: [TimeEntry]
    @State private var scale: Scale
    @State private var anchor: Date
    @State private var hourHeight: CGFloat = 44
    @State private var selected: TimeEntry?
    @State private var entryEditor: EntryEditor.Target?
    @State private var deleting: TimeEntry?

    private var gutter: CGFloat { Zoom.size(52) }
    private var calendar: Calendar { .current }

    init(scale: Scale = .week, anchor: Date = .now) {
        _scale = State(initialValue: scale)
        _anchor = State(initialValue: anchor)
    }

    var body: some View {
        let now = store.now
        let interval = calendar.dateInterval(of: scale == .day ? .day : .weekOfYear, for: anchor)!
        let days = (0..<(scale == .day ? 1 : 7)).map { calendar.date(byAdding: .day, value: $0, to: interval.start)! }
        let visible = entries.filter { $0.start < interval.end && ($0.end ?? now) > interval.start }
        let counted = visible.filter { interval.contains($0.start) }

        VStack(spacing: 0) {
            PeriodHeader(
                title: title(interval),
                onPrevious: { move(-1) },
                onToday: { anchor = .now },
                onNext: { move(1) }
            ) {
                if counted.isEmpty {
                    Text(scale == .day ? "Nada registrado neste dia" : "Nada registrado nesta semana")
                        .foregroundStyle(.secondary)
                } else {
                    PeriodTotal(
                        amount: counted.amount(at: now),
                        seconds: counted.reduce(0) { $0 + $1.duration(at: now) }
                    )
                }
            }
            dayTitles(days, now: now)
            Divider()
            GeometryReader { geometry in
                ScrollViewReader { proxy in
                    ScrollView {
                        grid(days: days, entries: visible, now: now, width: geometry.size.width)
                    }
                    .onAppear { proxy.scrollTo(firstHour(visible), anchor: .top) }
                    .onChange(of: anchor) { proxy.scrollTo(firstHour(visible), anchor: .top) }
                }
            }
        }
        .background(.background)
        .overlay(alignment: .bottomLeading) { zoomButtons }
        .navigationTitle("Linha do tempo")
        .zoomedControls()
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Picker("Escala", selection: $scale) {
                    Text("Dia").tag(Scale.day)
                    Text("Semana").tag(Scale.week)
                }
                .pickerStyle(.segmented)
                .buttonBorderShape(.capsule)
            }
        }
        .sheet(item: $entryEditor) { EntryEditor(target: $0) }
        .confirmationDialog(
            "Apagar o registro de \(deleting?.duration(at: now).hm ?? "") em \(deleting?.task?.name ?? "")?",
            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })
        ) {
            Button("Apagar", role: .destructive) {
                if let deleting { context.delete(deleting); store.save() }
            }
        }
    }

    // MARK: Pieces

    private func dayTitles(_ days: [Date], now: Date) -> some View {
        HStack(spacing: 0) {
            Color.clear.frame(width: gutter, height: 1)
            ForEach(days, id: \.self) { day in
                let isToday = calendar.isDate(day, inSameDayAs: now)
                HStack(spacing: Theme.Space.xs) {
                    Text(weekdayShort(day))
                    Text(day.formatted(.dateTime.day()))
                        .fontWeight(isToday ? .semibold : .regular)
                        .foregroundStyle(isToday ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
                        .padding(.horizontal, isToday ? 5 : 0)
                        .background {
                            if isToday { Capsule().fill(.tint) }
                        }
                }
                .frame(maxWidth: .infinity)
            }
        }
        .padding(.vertical, Theme.Space.s)
    }

    private func grid(days: [Date], entries: [TimeEntry], now: Date, width: CGFloat) -> some View {
        let columnWidth = max(0, (width - gutter) / CGFloat(days.count))
        let blocks = Self.blocks(entries, days: days, now: now, calendar: calendar)
        let todayIndex = days.firstIndex { calendar.isDate($0, inSameDayAs: now) }
        let nowY = CGFloat(now.timeIntervalSince(calendar.startOfDay(for: now)) / 3600) * hourHeight

        return ZStack(alignment: .topLeading) {
            VStack(spacing: 0) {
                ForEach(0..<24, id: \.self) { hour in
                    HStack(alignment: .top, spacing: Theme.Space.s) {
                        Text(hour == 0 ? "" : String(format: "%02d:00", hour))
                            .font(.zoomed(.caption2).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: gutter - Theme.Space.s, alignment: .trailing)
                            .offset(y: -7)
                        Rectangle().fill(Theme.hairline).frame(height: 1)
                    }
                    .frame(height: hourHeight, alignment: .top)
                    .id(hour)
                }
            }
            ForEach(1..<max(days.count, 1), id: \.self) { index in
                Rectangle()
                    .fill(Theme.hairline)
                    .frame(width: 1, height: hourHeight * 24)
                    .offset(x: gutter + columnWidth * CGFloat(index))
            }
            ForEach(blocks) { block in
                let laneWidth = columnWidth / CGFloat(block.lanes)
                TimelineBlock(
                    entry: block.entry,
                    now: now,
                    height: max(3, CGFloat(block.bottom - block.top) / 60 * hourHeight),
                    isSelected: Binding(get: { selected == block.entry }, set: { if !$0 { selected = nil } }),
                    onEdit: { selected = nil; entryEditor = .edit(block.entry) },
                    onDelete: {
                        selected = nil
                        if block.entry.duration(at: now) > 0 { deleting = block.entry } else { context.delete(block.entry); store.save() }
                    }
                )
                .frame(width: max(0, laneWidth - 3), height: max(3, CGFloat(block.bottom - block.top) / 60 * hourHeight - 1))
                .offset(x: gutter + columnWidth * CGFloat(block.day) + laneWidth * CGFloat(block.lane) + 1, y: CGFloat(block.top) / 60 * hourHeight)
                .onTapGesture(count: 2) { entryEditor = .edit(block.entry) }
                .onTapGesture { selected = block.entry }
            }
            if let todayIndex {
                Rectangle()
                    .fill(.red)
                    .frame(width: max(0, width - gutter), height: 1.5)
                    .offset(x: gutter, y: nowY)
                    .accessibilityHidden(true)
                Circle()
                    .fill(.red)
                    .frame(width: 7, height: 7)
                    .offset(x: gutter + columnWidth * CGFloat(todayIndex) - 3.5, y: nowY - 3)
                    .accessibilityHidden(true)
            }
        }
        .frame(height: hourHeight * 24, alignment: .topLeading)
        .padding(.top, Theme.Space.s)
    }

    private var zoomButtons: some View {
        VStack(spacing: 0) {
            Button("Aproximar", systemImage: "plus") { hourHeight = min(160, hourHeight * 1.25) }
                .frame(width: 28, height: 26)
            Divider().frame(width: 14)
            Button("Afastar", systemImage: "minus") { hourHeight = max(20, hourHeight / 1.25) }
                .frame(width: 28, height: 26)
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.plain)
        .contentShape(.rect)
        .padding(.vertical, Theme.Space.xs)
        .glassEffect(.regular, in: .capsule)
        .padding(Theme.Space.m)
    }

    // MARK: Helpers

    private func title(_ interval: DateInterval) -> Text {
        (scale == .day ? ReportScale.day : .week).title(interval)
    }

    private func weekdayShort(_ day: Date) -> String {
        let name = day.formatted(.dateTime.weekday(.abbreviated).locale(ptBR)).replacingOccurrences(of: ".", with: "")
        return name.prefix(1).uppercased() + name.dropFirst()
    }

    private func move(_ step: Int) {
        anchor = calendar.date(byAdding: scale == .day ? .day : .weekOfYear, value: step, to: anchor) ?? anchor
    }

    private func firstHour(_ entries: [TimeEntry]) -> Int {
        let hours = entries.map { calendar.component(.hour, from: $0.start) }
        return max(0, (hours.min() ?? 9) - 1)
    }

    struct Block: Identifiable {
        let id: String
        let entry: TimeEntry
        let day: Int
        /// Minutes from the day's midnight.
        let top: Double
        let bottom: Double
        var lane = 0
        var lanes = 1
    }

    /// Cuts entries at midnight and puts entries that overlap on the same day side by side.
    static func blocks(_ entries: [TimeEntry], days: [Date], now: Date, calendar: Calendar) -> [Block] {
        days.enumerated().flatMap { index, dayStart in
            let dayEnd = calendar.date(byAdding: .day, value: 1, to: dayStart)!
            var blocks = entries.compactMap { entry -> Block? in
                let start = max(entry.start, dayStart)
                let end = min(entry.end ?? now, dayEnd)
                guard end > start else { return nil }
                return Block(
                    id: "\(entry.persistentModelID.hashValue)-\(index)",
                    entry: entry,
                    day: index,
                    top: start.timeIntervalSince(dayStart) / 60,
                    bottom: end.timeIntervalSince(dayStart) / 60
                )
            }
            .sorted { $0.top < $1.top }
            var laneEnds: [Double] = []
            for i in blocks.indices {
                if let lane = laneEnds.firstIndex(where: { $0 <= blocks[i].top }) {
                    blocks[i].lane = lane
                    laneEnds[lane] = blocks[i].bottom
                } else {
                    blocks[i].lane = laneEnds.count
                    laneEnds.append(blocks[i].bottom)
                }
            }
            return blocks.map { var block = $0; block.lanes = max(1, laneEnds.count); return block }
        }
    }
}

/// One entry on the timeline: a tinted block with the project's colour bar, the task when it fits,
/// and the details in a popover on click.
struct TimelineBlock: View {
    let entry: TimeEntry
    let now: Date
    let height: CGFloat
    @Binding var isSelected: Bool
    let onEdit: () -> Void
    let onDelete: () -> Void

    var body: some View {
        let color = Theme.projectColor(entry.task?.colorName ?? "blue")
        let range = "\(entry.start.timeLabel)–\(entry.end?.timeLabel ?? "agora")"
        RoundedRectangle(cornerRadius: 4)
            .fill(color.opacity(isSelected ? 0.4 : 0.2))
            .overlay(alignment: .leading) {
                Rectangle().fill(color).frame(width: Theme.barWidth)
            }
            .overlay(alignment: .topLeading) {
                if height >= 16 {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(entry.task?.name ?? "")
                            .font(.zoomed(.caption).weight(.semibold))
                            .foregroundStyle(color)
                            .lineLimit(1)
                        if height >= 34, let folder = entry.task?.folder?.name {
                            Text(folder)
                                .font(.zoomed(.caption2).weight(.semibold))
                                .textCase(.uppercase)
                                .foregroundStyle(color.opacity(0.7))
                                .lineLimit(1)
                        }
                    }
                    .padding(.leading, Theme.barWidth + 4)
                    .padding(.top, 2)
                }
            }
            .clipShape(.rect(cornerRadius: 4))
            .contentShape(.rect)
            .help("\(entry.task?.name ?? "") · \(range) · \(entry.duration(at: now).hm)")
            .accessibilityElement()
            .accessibilityLabel("\(entry.task?.name ?? ""), \(range)")
            .accessibilityAddTraits(.isButton)
            .popover(isPresented: $isSelected, arrowEdge: .trailing) {
                VStack(alignment: .leading, spacing: Theme.Space.s) {
                    TaskLabel(task: entry.task, font: .zoomed(.headline))
                    Text("\(range) · \(entry.duration(at: now).hm)")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    if let amount = entry.amount(at: now) {
                        Text(amount.brl)
                            .monospacedDigit()
                    }
                    HStack {
                        Button("Apagar", role: .destructive, action: onDelete)
                            .foregroundStyle(.red)
                        Spacer()
                        Button("Editar…", action: onEdit)
                            .buttonStyle(.glassProminent)
                    }
                    .buttonStyle(.glass)
                    .padding(.top, Theme.Space.xs)
                }
                .padding(Theme.Space.l)
                .frame(width: Zoom.size(260))
            }
    }
}

/// The period line of Linha do tempo and Relatórios: ‹ • ›, the period in words, and what goes on the right.
struct PeriodHeader<Trailing: View>: View {
    let title: Text
    var canMove = true
    let onPrevious: () -> Void
    let onToday: () -> Void
    let onNext: () -> Void
    @ViewBuilder let trailing: Trailing

    var body: some View {
        HStack(spacing: Theme.Space.m) {
            HStack(spacing: Theme.Space.xs) {
                Button("Anterior", systemImage: "chevron.left", action: onPrevious)
                Button("Hoje", systemImage: "circle.fill", action: onToday)
                    .imageScale(.small)
                    .foregroundStyle(.tertiary)
                Button("Próximo", systemImage: "chevron.right", action: onNext)
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.plain)
            .font(.zoomed(.title3))
            .foregroundStyle(.secondary)
            .disabled(!canMove)
            title
                .font(.zoomed(.title2))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Spacer(minLength: Theme.Space.m)
            trailing
        }
        .padding(.horizontal, Theme.Space.xl)
        .padding(.vertical, Theme.Space.m)
    }
}

/// "R$ 289,91 | 3:37".
struct PeriodTotal: View {
    let amount: Decimal?
    let seconds: TimeInterval

    var body: some View {
        HStack(spacing: Theme.Space.s) {
            if let amount {
                Text(amount.brl).foregroundStyle(.secondary)
                Rectangle().fill(Theme.hairline).frame(width: 1, height: 18)
            }
            Text(seconds.hm).fontWeight(.medium)
        }
        .font(.zoomed(.title3).monospacedDigit())
        .fontDesign(.rounded)
    }
}

import SwiftUI

// Shared pieces from docs/design-system.md › Componentes.

/// What the players (popover top, sidebar bottom) show: the running entry, or the last one when stopped.
struct PlayerState {
    enum Status {
        case running(viaClaude: Bool)
        case stopped
        /// Ended by the idle auto-pause, not by the person.
        case paused(at: Date, idleMinutes: Int)
        case empty
    }

    let entry: TimeEntry?
    let status: Status

    var isRunning: Bool {
        if case .running = status { true } else { false }
    }
}

extension PlayerState {
    init(store: TimerStore) {
        if let running = store.running {
            entry = running
            status = .running(viaClaude: running.source == .claude)
        } else if let latest = store.latest {
            entry = latest
            if let paused = store.autoPaused {
                status = .paused(at: paused.at, idleMinutes: store.idleMinutes)
            } else {
                status = .stopped
            }
        } else {
            entry = nil
            status = .empty
        }
    }
}

/// The big play/pause glyph of a player. Plays the last task again, or stops the running one.
struct PlayerButton: View {
    let state: PlayerState
    var size: CGFloat = 30

    @Environment(TimerStore.self) private var store

    var body: some View {
        let task = state.entry?.task
        Button {
            if state.isRunning { store.stop(state.entry) } else if let task { store.start(task) }
        } label: {
            let size = Zoom.size(self.size)
            Image(systemName: state.isRunning ? "pause.fill" : "play.fill")
                .font(.system(size: size))
                .foregroundStyle(.tint)
                .frame(width: size * 1.2, height: size * 1.2)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(task == nil)
        .keyboardShortcut(.space, modifiers: [])
        .accessibilityLabel(state.isRunning ? "Stop" : "Resume \(task?.name ?? "")")
        .help(state.isRunning ? "Stop" : "Resume")
    }
}

/// Round play/pause button in task lists: tinted circle, glyph in the accent colour.
struct PlayCircle: View {
    let isRunning: Bool
    var size: CGFloat = 22
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            let size = Zoom.size(self.size)
            Image(systemName: isRunning ? "pause.fill" : "play.fill")
                .font(.system(size: size * 0.45, weight: .bold))
                .foregroundStyle(isRunning ? AnyShapeStyle(.white) : AnyShapeStyle(.tint))
                .frame(width: size, height: size)
                .background(Circle().fill(isRunning ? AnyShapeStyle(.tint) : AnyShapeStyle(.tint.opacity(0.18))))
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isRunning ? "Stop" : "Start")
        .help(isRunning ? "Stop" : "Start")
    }
}

/// The folder, as "NOVEMBER 2026", above a task name.
struct FolderCaption: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.zoomed(.caption2).weight(.semibold))
            .textCase(.uppercase)
            .foregroundStyle(.secondary)
            .lineLimit(1)
    }
}

/// A task's name with its folder above, cut to one line each with the full name on hover.
struct TaskLabel: View {
    let task: TaskItem?
    var font: Font?
    var showsFolder = true

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if showsFolder, let folder = task?.folder?.name {
                FolderCaption(text: folder)
            }
            Text(task?.name ?? String(localized: "No task"))
                .font(font ?? .zoomed(.body))
                .foregroundStyle(task == nil ? .secondary : .primary)
                .lineLimit(1)
        }
        .help([task?.folder?.name, task?.name].compactMap(\.self).joined(separator: " › "))
    }
}

/// One entry: end over start, the project's colour bar, folder and task, value and duration.
/// A running entry reads "now" and ticks in the accent colour.
struct EntryLine: View {
    let entry: TimeEntry
    let now: Date
    var showsFolder = true

    /// Wide enough for "10:00 AM" where the region writes 12-hour times.
    private static let timeWidth: CGFloat = DateFormatter.dateFormat(fromTemplate: "j", options: 0, locale: appLocale)?.contains("a") == true ? 60 : 44

    var body: some View {
        let running = entry.end == nil
        let duration = entry.duration(at: now)
        HStack(spacing: Theme.Space.m) {
            VStack(alignment: .trailing, spacing: 2) {
                Text(entry.end?.timeLabel ?? String(localized: "now"))
                    .fontWeight(.medium)
                    .foregroundStyle(running ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                Text(entry.start.timeLabel)
                    .foregroundStyle(.secondary)
            }
            .font(.zoomed(.caption).monospacedDigit())
            .lineLimit(1)
            .frame(width: Zoom.size(Self.timeWidth), alignment: .trailing)
            Capsule()
                .fill(Theme.projectColor(entry.task?.colorName ?? "blue"))
                .frame(width: Theme.barWidth)
            TaskLabel(task: entry.task, showsFolder: showsFolder)
            if entry.source == .claude {
                Image(systemName: "sparkle")
                    .font(.zoomed(.caption))
                    .foregroundStyle(.secondary)
                    .help("Counted by Claude")
                    .accessibilityLabel("via Claude")
            }
            Spacer(minLength: Theme.Space.s)
            if let amount = entry.amount(at: now) {
                Text(amount.money)
                    .font(.zoomed(.body).weight(.semibold).monospacedDigit())
            }
            Text(running ? duration.clock : duration.hm)
                .font(.zoomed(.body).weight(.semibold).monospacedDigit())
                .foregroundStyle(running ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                .frame(minWidth: Zoom.size(56), alignment: .trailing)
        }
        .frame(minHeight: Zoom.size(36))
        .padding(.vertical, Theme.Space.xs)
        .padding(.horizontal, Theme.Space.m)
    }
}

/// "Thursday, December 10" with the day's value and hours, above the day's card.
struct DayHeader: View {
    let day: Date
    let amount: Decimal?
    let seconds: TimeInterval

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.Space.l) {
            Text("\(Text(day.weekdayTitle).fontWeight(.semibold).foregroundStyle(.primary)), \(day.dayMonth)")
                .lineLimit(1)
            Spacer(minLength: Theme.Space.s)
            if let amount {
                Text(amount.money)
            }
            Text(seconds.hm)
                .frame(minWidth: Zoom.size(56), alignment: .trailing)
        }
        .font(.zoomed(.headline).weight(.regular).monospacedDigit())
        .foregroundStyle(.secondary)
        .padding(.horizontal, Theme.Space.l + Theme.Space.m)
        .padding(.top, Theme.Space.l)
        .padding(.bottom, Theme.Space.s)
    }
}

/// Entries grouped by the day they started, newest first, one card per day, with the day header pinned while scrolling.
struct EntriesList: View {
    let entries: [TimeEntry]
    let now: Date
    let onEdit: (TimeEntry) -> Void
    let onDelete: (TimeEntry) -> Void

    @Environment(TimerStore.self) private var store

    var body: some View {
        let calendar = Calendar.current
        let days = Dictionary(grouping: entries) { calendar.startOfDay(for: $0.start) }
            .sorted { $0.key > $1.key }
        LazyVStack(alignment: .leading, spacing: 0, pinnedViews: .sectionHeaders) {
            ForEach(days, id: \.key) { day, dayEntries in
                let sorted = dayEntries.sorted { $0.start > $1.start }
                Section {
                    card(sorted)
                } header: {
                    DayHeader(
                        day: day,
                        amount: sorted.amount(at: now),
                        seconds: sorted.reduce(0) { $0 + $1.duration(at: now) }
                    )
                    .background(.background)
                }
            }
        }
        .padding(.bottom, Theme.Space.l)
    }

    private func card(_ sorted: [TimeEntry]) -> some View {
        VStack(spacing: 0) {
            ForEach(sorted.indices, id: \.self) { index in
                if index > 0 {
                    Divider().padding(.leading, 44 + Theme.Space.m * 2 + Theme.barWidth)
                }
                line(sorted[index], showsFolder: showsFolder(at: index, in: sorted))
            }
        }
        .background(Theme.cardFill, in: .rect(cornerRadius: Theme.rowRadius + 2))
        .padding(.horizontal, Theme.Space.l)
    }

    /// The folder shows once per run of entries in the same folder.
    private func showsFolder(at index: Int, in sorted: [TimeEntry]) -> Bool {
        guard index > 0 else { return true }
        let previous: TaskFolder? = sorted[index - 1].task?.folder
        let current: TaskFolder? = sorted[index].task?.folder
        return previous?.persistentModelID != current?.persistentModelID
    }

    private func line(_ entry: TimeEntry, showsFolder: Bool) -> some View {
        EntryLine(entry: entry, now: now, showsFolder: showsFolder)
            .contentShape(.rect)
            .onTapGesture(count: 2) { onEdit(entry) }
            .contextMenu {
                Button("Edit Entry…") { onEdit(entry) }
                if let task = entry.task, entry.end != nil {
                    Button("Resume \(task.name)") { store.start(task) }
                }
                Divider()
                Button("Delete Entry…", role: .destructive) { onDelete(entry) }
            }
    }
}

/// Sidebar bottom: play/pause, the clock and the task, like a small version of the popover's player.
struct MiniPlayer: View {
    /// Lets the gallery draw a given state; the app passes nil and follows the store.
    var preview: PlayerState?
    @Environment(TimerStore.self) private var store

    var body: some View {
        let state = preview ?? PlayerState(store: store)
        HStack(spacing: Theme.Space.s) {
            PlayerButton(state: state, size: 18)
            VStack(alignment: .leading, spacing: 0) {
                Text((state.entry?.duration(at: store.now) ?? 0).clock)
                    .font(.zoomed(.headline).monospacedDigit())
                    .fontDesign(.rounded)
                    .foregroundStyle(state.isRunning ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                Text(state.entry?.task?.name ?? String(localized: "No task"))
                    .font(.zoomed(.caption))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(Theme.Space.s)
        .glassEffect(.regular, in: .rect(cornerRadius: Theme.rowRadius))
        .padding(Theme.Space.s)
    }
}

/// The 12 project colours; the chosen one gets a ring.
struct ProjectColorPicker: View {
    @Binding var selection: String
    var perRow = Theme.projectColors.count

    var body: some View {
        let colors = Theme.projectColors
        let rows = stride(from: 0, to: colors.count, by: perRow).map { Array(colors[$0..<min($0 + perRow, colors.count)]) }
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            ForEach(rows, id: \.self) { row in
                HStack(spacing: Theme.Space.s) {
                    ForEach(row, id: \.self, content: swatch)
                }
            }
        }
    }

    private func swatch(_ name: String) -> some View {
        Button {
            selection = name
        } label: {
            ProjectDot(colorName: name, size: 16)
                .padding(3)
                .overlay {
                    if selection == name {
                        Circle().strokeBorder(Theme.projectColor(name), lineWidth: 2)
                    }
                }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name)
        .accessibilityAddTraits(selection == name ? .isSelected : [])
    }
}

/// The one empty-state piece: what's missing, what to do, and the action that fixes it.
struct EmptyState<Actions: View>: View {
    let title: LocalizedStringKey
    let systemImage: String
    let message: LocalizedStringKey
    @ViewBuilder let actions: Actions

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: systemImage)
        } description: {
            Text(message)
        } actions: {
            actions
        }
    }
}

/// Whole-app problem at the top of a screen: what failed, and the action that retries it.
struct ProblemBanner: View {
    let title: LocalizedStringKey
    /// The system's own words for the failure, shown as they are.
    let detail: String
    let actionTitle: LocalizedStringKey
    let action: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: Theme.Space.s) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: Theme.Space.s) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.zoomed(.body).weight(.semibold))
                    Text(detail).font(.zoomed(.subheadline)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Button(actionTitle, action: action)
                    .buttonStyle(.glass)
            }
            Spacer(minLength: 0)
        }
        .padding(Theme.Space.m)
        .glassEffect(.regular.tint(.orange.opacity(0.15)), in: .rect(cornerRadius: Theme.cardRadius))
    }
}

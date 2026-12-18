import SwiftData
import SwiftUI

/// The menu bar popover: the player on top, search and recent tasks, and the totals of today, the week and the month.
struct MenuBarView: View {
    @Environment(TimerStore.self) private var store
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @Query(MenuBarView.recentDescriptor) private var recentEntries: [TimeEntry]
    @Query(sort: \TaskItem.name) private var allTasks: [TaskItem]
    @State private var search: String
    @State private var popover = WindowRef()

    init(initialSearch: String = "") {
        _search = State(initialValue: initialSearch)
    }

    // shortcut: only the last 400 entries feed the recent tasks and the totals; fine unless a month has 400+ entries.
    static var recentDescriptor: FetchDescriptor<TimeEntry> {
        var descriptor = FetchDescriptor<TimeEntry>(sortBy: [SortDescriptor(\.start, order: .reverse)])
        descriptor.fetchLimit = 400
        return descriptor
    }

    var body: some View {
        let state = PlayerState(store: store)
        VStack(alignment: .leading, spacing: 0) {
            if let error = store.serverError {
                ProblemBanner(
                    title: "Claude can't reach TimeCounter",
                    detail: error,
                    actionTitle: "Try Again",
                    action: { store.startServer() }
                )
                .padding(Theme.Space.m)
            }
            PlayerHeader(state: state, now: store.now)
            otherTimers
            if state.entry == nil {
                EmptyState(
                    title: "No tasks yet",
                    systemImage: "timer",
                    message: "Create a project, link the folder where you work and Claude starts counting on its own."
                ) {
                    Button("Open TimeCounter", action: openMainWindow)
                        .buttonStyle(.glassProminent)
                }
                .frame(height: 220)
            } else {
                taskList
                totals
            }
            footer
        }
        .frame(width: Zoom.size(Theme.popoverWidth))
        .background(WindowReader(ref: popover))
    }

    /// Timers running beside the one the player shows: Claude sessions working in parallel, or the user's own.
    @ViewBuilder private var otherTimers: some View {
        let others = store.runningEntries.dropFirst()
        if !others.isEmpty {
            VStack(alignment: .leading, spacing: Theme.Space.s) {
                Text("Also counting")
                    .font(.zoomed(.caption).weight(.semibold))
                    .textCase(.uppercase)
                    .foregroundStyle(.secondary)
                VStack(spacing: 0) {
                    ForEach(Array(others.enumerated()), id: \.element.id) { index, entry in
                        if index > 0 { Divider().padding(.leading, 30) }
                        HStack(spacing: Theme.Space.s) {
                            PlayCircle(isRunning: true) { store.stop(entry) }
                                .accessibilityLabel("Stop \(entry.task?.name ?? "")")
                            TaskLabel(task: entry.task)
                            Spacer(minLength: Theme.Space.s)
                            Text(entry.duration(at: store.now).clock)
                                .font(.zoomed(.subheadline).monospacedDigit())
                                .foregroundStyle(.tint)
                        }
                        .frame(minHeight: Zoom.size(40))
                        .padding(.horizontal, Theme.Space.s)
                    }
                }
                .background(Theme.cardFill, in: .rect(cornerRadius: Theme.rowRadius + 2))
            }
            .padding([.horizontal, .top], Theme.Space.m)
        }
    }

    @ViewBuilder private var taskList: some View {
        let query = search.trimmingCharacters(in: .whitespaces)
        let tasks = query.isEmpty
            ? Self.uniqueTasks(recentEntries, limit: 5)
            : Array(allTasks.filter { $0.name.localizedStandardContains(query) || ($0.folder?.name.localizedStandardContains(query) ?? false) }
                .sorted { ($0.lastStart ?? .distantPast) > ($1.lastStart ?? .distantPast) }
                .prefix(8))
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            HStack(spacing: Theme.Space.s) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("Search tasks", text: $search)
                    .textFieldStyle(.plain)
            }
            .padding(.horizontal, Theme.Space.m)
            .frame(height: Zoom.size(30))
            .glassEffect(.regular, in: .capsule)
            Text(query.isEmpty ? "Recent tasks" : "Results")
                .font(.zoomed(.caption).weight(.semibold))
                .textCase(.uppercase)
                .foregroundStyle(.secondary)
                .padding(.top, Theme.Space.xs)
            if tasks.isEmpty {
                VStack(spacing: Theme.Space.s) {
                    Text("No tasks matching \u{201C}\(query)\u{201D}")
                        .foregroundStyle(.secondary)
                    Button("Clear Search") { search = "" }
                        .buttonStyle(.glass)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, Theme.Space.l)
            }
            VStack(spacing: 0) {
                ForEach(Array(tasks.enumerated()), id: \.element.id) { index, task in
                    let isRunning = task.isRunning
                    if index > 0 { Divider().padding(.leading, 30) }
                    HStack(spacing: Theme.Space.s) {
                        PlayCircle(isRunning: isRunning) { store.toggle(task) }
                            .accessibilityLabel(isRunning ? "Stop \(task.name)" : "Start \(task.name)")
                        TaskLabel(task: task)
                        Spacer(minLength: Theme.Space.s)
                        Text(task.total(at: store.now).hm)
                            .font(.zoomed(.subheadline).monospacedDigit())
                            .foregroundStyle(isRunning ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                    }
                    .frame(minHeight: Zoom.size(40))
                    .padding(.horizontal, Theme.Space.s)
                }
            }
            .background(tasks.isEmpty ? .clear : Theme.cardFill, in: .rect(cornerRadius: Theme.rowRadius + 2))
        }
        .padding(Theme.Space.m)
    }

    private var totals: some View {
        let now = store.now
        let calendar = Calendar.current
        let periods: [(String, Date)] = [
            (String(localized: "Today"), calendar.startOfDay(for: now)),
            (String(localized: "This week"), calendar.dateInterval(of: .weekOfYear, for: now)?.start ?? now),
            (String(localized: "This month"), calendar.dateInterval(of: .month, for: now)?.start ?? now),
        ]
        return HStack(alignment: .top, spacing: Theme.Space.s) {
            ForEach(periods, id: \.0) { title, start in
                let entries = recentEntries.filter { $0.start >= start }
                let seconds = entries.reduce(0) { $0 + $1.duration(at: now) }
                let amount = entries.isEmpty ? Decimal(0).money : entries.amount(at: now)?.money
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.zoomed(.caption2).weight(.semibold))
                        .textCase(.uppercase)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Text(seconds.hm)
                        .font(.zoomed(.title3).monospacedDigit())
                        .fontDesign(.rounded)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    if let amount {
                        Text(amount)
                            .font(.zoomed(.caption).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(Theme.Space.s)
                .background(Theme.cardFill, in: .rect(cornerRadius: Theme.rowRadius))
            }
        }
        .padding(Theme.Space.m)
    }

    private var footer: some View {
        HStack {
            Menu {
                Button("Settings…") { leavePopover { openSettings() } }
                Divider()
                Button("Quit TimeCounter") { NSApp.terminate(nil) }
            } label: {
                Image(systemName: "gearshape")
                    .font(.zoomed(.body))
            }
            .menuStyle(.button)
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("Settings and Quit")
            .help("Settings and Quit")
            Spacer()
            Button(action: openMainWindow) {
                Label("Open TimeCounter", systemImage: "macwindow")
                    .font(.zoomed(.body))
            }
            .buttonStyle(.glass)
            .help("Open the TimeCounter window")
        }
        .padding(.horizontal, Theme.Space.l)
        .padding(.bottom, Theme.Space.xl)
        .padding(.top, Theme.Space.s)
    }

    private func openMainWindow() {
        leavePopover { openWindow(id: "main") }
    }

    /// Opens a window in front and closes the popover, which otherwise stays over it.
    private func leavePopover(_ open: () -> Void) {
        let window = popover.window
        open()
        // Without a Dock icon the app isn't active, and the window would open behind the others.
        NSApp.activate()
        window?.close()
    }

    static func uniqueTasks(_ entries: [TimeEntry], limit: Int) -> [TaskItem] {
        var seen = Set<PersistentIdentifier>()
        var tasks: [TaskItem] = []
        for entry in entries {
            guard let task = entry.task, seen.insert(task.persistentModelID).inserted else { continue }
            tasks.append(task)
            if tasks.count == limit { break }
        }
        return tasks
    }
}

/// Top of the popover, as a card: big play/pause and clock, the task, and when it started and ended.
struct PlayerHeader: View {
    let state: PlayerState
    let now: Date

    var body: some View {
        let entry = state.entry
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            HStack(spacing: Theme.Space.s) {
                PlayerButton(state: state)
                Text((entry?.duration(at: now) ?? 0).clock)
                    .font(.system(size: Zoom.size(44), weight: .light).monospacedDigit())
                    .fontDesign(.rounded)
                    .foregroundStyle(state.isRunning ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            }
            TaskLabel(task: entry?.task, font: .zoomed(.title3).weight(.semibold))
                .padding(.leading, 44)
            // The only note kept: after an automatic pause the time since then didn't count.
            if case let .paused(at, idleMinutes) = state.status {
                Text("Paused at \(at.timeLabel) after \(idleMinutes) min without Claude activity")
                    .font(.zoomed(.subheadline))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 44)
            }
        }
        .padding(Theme.Space.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.bandFill, in: .rect(cornerRadius: Theme.cardRadius))
        .padding([.horizontal, .top], Theme.Space.m)
    }
}

/// Menu bar item: a play/pause pill and the running clock, or the last entry's time when stopped.
/// Takes the store directly because the scene's environment doesn't reach a MenuBarExtra label.
struct MenuBarLabel: View {
    let store: TimerStore

    private var entry: TimeEntry? { store.running ?? store.latest }
    private var isRunning: Bool { entry.map { $0.end == nil } ?? false }

    var body: some View {
        let clock = (entry?.duration(at: store.now) ?? 0).clock
        let others = max(0, store.runningEntries.count - 1)
        Image(nsImage: Self.label(others > 0 ? "\(clock) +\(others)" : clock, running: isRunning))
            .accessibilityLabel(!isRunning ? "Stopped, \(clock)" : others > 0 ? "Counting, \(clock), and \(others) more" : "Counting, \(clock)")
    }

    /// Pill and clock in one template image, so both share a vertical centre and the menu bar
    /// tints them in light and dark. A separate title sits on the bar's baseline, off the pill's centre.
    private static func label(_ clock: String, running: Bool) -> NSImage {
        let font = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        let text = NSAttributedString(string: clock, attributes: [.font: font, .foregroundColor: NSColor.black])
        let pill = NSSize(width: 34, height: 20), gap: CGFloat = 6
        let size = NSSize(width: pill.width + gap + ceil(text.size().width), height: 22)
        let image = NSImage(size: size, flipped: false) { rect in
            let pillRect = NSRect(x: 0, y: (rect.height - pill.height) / 2, width: pill.width, height: pill.height)
            NSColor.black.withAlphaComponent(0.25).setFill()
            NSBezierPath(roundedRect: pillRect, xRadius: pill.height / 2, yRadius: pill.height / 2).fill()
            let config = NSImage.SymbolConfiguration(pointSize: 13, weight: .medium)
            if let glyph = NSImage(systemSymbolName: running ? "pause.fill" : "play.fill", accessibilityDescription: nil)?.withSymbolConfiguration(config) {
                let origin = NSPoint(x: pillRect.midX - glyph.size.width / 2, y: pillRect.midY - glyph.size.height / 2)
                glyph.draw(at: origin, from: .zero, operation: .sourceOver, fraction: 0.6)
            }
            // Digits are cap-height tall, so centring the cap height centres the clock on the pill.
            let baseline = (rect.midY - font.capHeight / 2).rounded()
            text.draw(with: NSRect(x: pill.width + gap, y: baseline, width: rect.width, height: 0), options: [])
            return true
        }
        image.isTemplate = true
        return image
    }
}

/// The window a view is in, for actions on the window itself.
final class WindowRef {
    weak var window: NSWindow?
}

/// Keeps `ref` pointing at the window this background is in.
struct WindowReader: NSViewRepresentable {
    let ref: WindowRef

    func makeNSView(context: Context) -> NSView { Reader(ref: ref) }
    func updateNSView(_ view: NSView, context: Context) {}

    final class Reader: NSView {
        let ref: WindowRef

        init(ref: WindowRef) {
            self.ref = ref
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            ref.window = window
        }
    }
}

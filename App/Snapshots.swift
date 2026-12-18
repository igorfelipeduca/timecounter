#if DEBUG
import AppKit
import SwiftData
import SwiftUI

/// `TimeCounter --snapshots <dir>` renders every board (the gallery and each screen state) in light and
/// dark with in-memory sample data, then quits. Liquid Glass is drawn by the window server and never shows
/// in an offscreen render, so this keeps the display awake and captures real windows with screencapture.
/// `TC_BOARDS=01,02a` renders only the boards whose names start with those prefixes.
enum Snapshots {
    static var requestedDirectory: URL? {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--snapshots"), i + 1 < args.count else { return nil }
        return URL(fileURLWithPath: args[i + 1])
    }

    enum Chrome {
        case plain, popover, window
    }

    struct Board {
        let name: String
        /// Height 0 = fit the content.
        let size: CGSize
        var chrome = Chrome.plain
        var zoom = 1.0
        let make: () -> AnyView
    }

    static func render(to dir: URL) {
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                pretendAppIsActive()
                let awake = Process()
                awake.executableURL = URL(fileURLWithPath: "/usr/bin/caffeinate")
                awake.arguments = ["-u", "-t", "300"]
                try? awake.run()
                Thread.sleep(forTimeInterval: 1.5)
                let only = ProcessInfo.processInfo.environment["TC_BOARDS"]?.split(separator: ",").map(String.init)
                // Boards share the app's defaults, so the user's own zoom is put back afterwards.
                let savedZoom = UserDefaults.standard.object(forKey: "zoom")
                for board in boards() where only?.contains(where: { board.name.hasPrefix($0) }) ?? true {
                    Zoom.shared.scale = board.zoom
                    for dark in [false, true] {
                        capture(board, dark: dark, to: dir.appending(path: "\(board.name)-\(dark ? "escuro" : "claro").png"))
                    }
                }
                UserDefaults.standard.set(savedZoom, forKey: "zoom")
                awake.terminate()
                exit(0)
            }
        }
    }

    static func capture(_ board: Board, dark: Bool, to url: URL) {
        let content = board.make()
            .environment(\.locale, appLocale)
            .environment(\.controlActiveState, .key)
        let root: AnyView = switch board.chrome {
        case .popover:
            AnyView(ZStack {
                LinearGradient(colors: [.indigo.opacity(0.55), .teal.opacity(0.45), .orange.opacity(0.35)], startPoint: .topLeading, endPoint: .bottomTrailing)
                content
                    .background(.regularMaterial, in: .rect(cornerRadius: 18))
                    .padding(28)
            })
        case .plain:
            AnyView(content.background(Color(nsColor: .windowBackgroundColor)))
        case .window:
            AnyView(content)
        }
        let controller = NSHostingController(rootView: root)
        let style: NSWindow.StyleMask
        if board.chrome == .window {
            controller.sceneBridgingOptions = [.toolbars, .title]
            style = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        } else {
            style = [.borderless]
        }
        let window = KeyWindow(contentRect: NSRect(origin: .zero, size: board.size), styleMask: style, backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentViewController = controller
        var size = board.size
        if size.height == 0 {
            controller.view.frame.size.width = size.width
            size.height = controller.view.fittingSize.height
        }
        window.setContentSize(size)
        window.setFrameOrigin(NSPoint(x: 60, y: 60))
        window.orderFrontRegardless()
        RunLoop.main.run(until: .now + 1.2)
        let shot = Process()
        shot.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        shot.arguments = ["-x", "-o", "-l", "\(window.windowNumber)", url.path]
        try? shot.run()
        shot.waitUntilExit()
        window.orderOut(nil)
    }

    static func boards() -> [Board] {
        func popover(_ store: TimerStore, search: String = "") -> AnyView {
            AnyView(MenuBarView(initialSearch: search).stored(store).zoomedRoot())
        }
        func window(_ store: TimerStore, _ screen: Screen = .tracking, _ detail: (any View)? = nil) -> AnyView {
            AnyView(MainView(initialScreen: screen, boardDetail: detail.map { AnyView($0) }).stored(store).zoomedRoot(controls: false))
        }
        func counting(_ store: TimerStore, minutes: Double = 25) -> TimerStore {
            let entry = store.start(store.latest!.task!, source: .claude, at: .now.addingTimeInterval(-minutes * 60))
            entry.lastActivity = .now
            return store
        }
        /// The latest task counting for the user, and two Claude sessions working beside it on other tasks.
        func parallel(_ store: TimerStore) -> TimerStore {
            let mine = store.latest!.task!
            let tasks = Array(store.projects.flatMap(\.taskList).filter { $0 != mine }.prefix(2))
            for (index, task) in tasks.enumerated() {
                let entry = store.start(task, source: .claude, at: .now.addingTimeInterval(-Double(50 - index * 30) * 60), session: "board-\(index)")
                entry.lastActivity = .now
            }
            store.start(mine, at: .now.addingTimeInterval(-15 * 60))
            return store
        }
        let windowSize = CGSize(width: 1180, height: 720)
        let popoverSize = CGSize(width: Theme.popoverWidth + 56, height: 0)
        let november = Calendar.current.date(from: DateComponents(year: 2026, month: 11, day: 15))!
        let nextWeek = Date.now.addingTimeInterval(7 * 86_400)
        let folderSize = CGSize(width: 320 + 56, height: 0)

        return [
            Board(name: "00-componentes", size: CGSize(width: 1500, height: 0)) {
                AnyView(ComponentGallery().stored(sample()))
            },
            Board(name: "01a-popover-contando-claude", size: popoverSize, chrome: .popover) { popover(counting(real())) },
            Board(name: "01b-popover-parado", size: popoverSize, chrome: .popover) { popover(real()) },
            Board(name: "01c-popover-pausado-sozinho", size: popoverSize, chrome: .popover) {
                let store = counting(real(), minutes: 40)
                store.running?.lastActivity = .now.addingTimeInterval(-25 * 60)
                store.pauseIfIdle(at: .now)
                return popover(store)
            },
            Board(name: "01d-popover-vazio", size: popoverSize, chrome: .popover) { popover(empty()) },
            Board(name: "01e-popover-busca-sem-resultado", size: popoverSize, chrome: .popover) { popover(real(), search: "fatura") },
            Board(name: "01f-popover-claude-sem-conexao", size: popoverSize, chrome: .popover) {
                let store = real()
                store.serverError = "Couldn't listen on ~/Library/Application Support/TimeCounter/timecounter.sock: Address already in use"
                return popover(store)
            },
            Board(name: "01g-popover-em-paralelo", size: popoverSize, chrome: .popover) { popover(parallel(real())) },
            Board(name: "02a-rastreamento", size: windowSize, chrome: .window) { window(real()) },
            Board(name: "02b-rastreamento-pasta", size: windowSize, chrome: .window) {
                let store = real()
                return window(store, .tracking, TrackingView(initialSelection: .folder(folder(store, "Novembro"))))
            },
            Board(name: "02c-rastreamento-contando", size: windowSize, chrome: .window) { window(counting(real())) },
            Board(name: "02d-rastreamento-tarefa-sem-tempo", size: windowSize, chrome: .window) {
                let store = real()
                let november = folder(store, "Novembro")
                let task = store.makeTask("Planejamento de dezembro", in: november.project!, folder: november)
                store.save()
                return window(store, .tracking, TrackingView(initialSelection: .task(task)))
            },
            Board(name: "02e-rastreamento-sem-projetos", size: windowSize, chrome: .window) { window(empty()) },
            Board(name: "02f-registro-editar", size: CGSize(width: 420, height: 0)) {
                let store = real()
                return AnyView(EntryEditor(target: .edit(store.latest!)).stored(store))
            },
            Board(name: "02g-registro-fim-antes-do-inicio", size: CGSize(width: 420, height: 0)) {
                let store = real()
                let entry = store.latest!
                return AnyView(EntryEditor(target: .edit(entry), start: entry.start, end: entry.start.addingTimeInterval(-600)).stored(store))
            },
            Board(name: "03a-linha-do-tempo-semana", size: windowSize, chrome: .window) { window(real(), .timeline) },
            Board(name: "03b-linha-do-tempo-semana-vazia", size: windowSize, chrome: .window) {
                window(real(), .timeline, TimelineScreen(anchor: nextWeek))
            },
            Board(name: "03c-linha-do-tempo-sobreposicao-e-meia-noite", size: windowSize, chrome: .window) {
                window(sample(), .timeline)
            },
            Board(name: "03d-linha-do-tempo-dia", size: windowSize, chrome: .window) {
                window(counting(real(), minutes: 70), .timeline, TimelineScreen(scale: .day))
            },
            Board(name: "04a-relatorios-semana", size: windowSize, chrome: .window) { window(real(), .reports) },
            Board(name: "04b-relatorios-mes-em-reais", size: windowSize, chrome: .window) {
                window(real(), .reports, ReportView(scale: .month, anchor: november, showMoney: true))
            },
            Board(name: "04c-relatorios-pasta-filtrada", size: windowSize, chrome: .window) {
                let store = real()
                return window(store, .reports, ReportView(scale: .year, filter: .folder(folder(store, "Novembro"))))
            },
            Board(name: "04d-relatorios-ano", size: windowSize, chrome: .window) {
                window(real(), .reports, ReportView(scale: .year))
            },
            Board(name: "04f-relatorios-em-paralelo", size: windowSize, chrome: .window) {
                window(parallel(real()), .reports, ReportView(scale: .day))
            },
            Board(name: "04e-relatorios-vazio", size: windowSize, chrome: .window) {
                window(real(), .reports, ReportView(scale: .week, anchor: nextWeek))
            },
            Board(name: "10a-ia-semana", size: windowSize, chrome: .window) { window(sample(), .reports) },
            Board(name: "10b-ia-pastas-sem-projeto", size: windowSize, chrome: .window) {
                window(real(), .reports, ReportView(scale: .month))
            },
            Board(name: "10c-ia-nenhuma-no-periodo", size: windowSize, chrome: .window) {
                window(sample(), .reports, ReportView(scale: .month, anchor: monthsAgo(1)))
            },
            Board(name: "10d-ia-filtro-tarefa", size: windowSize, chrome: .window) {
                let store = sample()
                let task = store.projects.flatMap(\.taskList).first { $0.name.hasPrefix("PIN-214") }!
                return window(store, .reports, ReportView(filter: .task(task)))
            },
            Board(name: "10e-ia-zoom-140", size: CGSize(width: windowSize.width * 1.4, height: windowSize.height * 1.4), chrome: .window, zoom: 1.4) {
                window(sample(), .reports)
            },
            Board(name: "05a-editor-novo-projeto", size: CGSize(width: 520, height: 0)) {
                AnyView(ProjectEditor(target: .new).stored(sample()))
            },
            Board(name: "05b-editor-nome-e-pasta-repetidos", size: CGSize(width: 520, height: 0)) {
                let store = sample()
                let pinecrest = project(store, "Pinecrest")
                let draft = ProjectEditor.Draft(name: "greenfield", colorName: "indigo", hourlyRate: 120, folderPath: project(store, "Greenfield").folderPath)
                return AnyView(ProjectEditor(target: .edit(pinecrest), draft: draft).stored(store))
            },
            Board(name: "05c-editor-pasta-nao-encontrada", size: CGSize(width: 520, height: 0)) {
                let store = sample()
                let pinecrest = project(store, "Pinecrest")
                let draft = ProjectEditor.Draft(name: "Pinecrest", colorName: "blue", hourlyRate: 80, folderPath: "/Volumes/Backup/projects/pinecrest")
                return AnyView(ProjectEditor(target: .edit(pinecrest), draft: draft).stored(store))
            },
            Board(name: "07a-editar-pasta", size: folderSize, chrome: .popover) {
                let store = real()
                return AnyView(FolderEditor(folder: folder(store, "Agosto")).stored(store))
            },
            Board(name: "07b-editar-pasta-valor-e-cor-proprios", size: folderSize, chrome: .popover) {
                let store = real()
                let august = folder(store, "Agosto")
                august.hourlyRate = 100
                august.colorName = "purple"
                return AnyView(FolderEditor(folder: august).stored(store))
            },
            Board(name: "07c-editar-pasta-nao-cobravel", size: folderSize, chrome: .popover) {
                let store = real()
                let august = folder(store, "Agosto")
                august.isBillable = false
                return AnyView(FolderEditor(folder: august).stored(store))
            },
            Board(name: "07d-rastreamento-pasta-com-valor-e-cor-proprios", size: windowSize, chrome: .window) {
                let store = real()
                let november = folder(store, "Novembro")
                november.hourlyRate = 100
                november.colorName = "purple"
                return window(store, .tracking, TrackingView(initialSelection: .folder(november)))
            },
            Board(name: "08a-zoom-140-rastreamento", size: CGSize(width: windowSize.width * 1.4, height: windowSize.height * 1.4), chrome: .window, zoom: 1.4) {
                window(counting(real()))
            },
            Board(name: "08b-zoom-140-popover", size: CGSize(width: popoverSize.width * 1.4, height: 0), chrome: .popover, zoom: 1.4) {
                popover(counting(real()))
            },
            Board(name: "08d-zoom-140-linha-do-tempo", size: CGSize(width: windowSize.width * 1.4, height: windowSize.height * 1.4), chrome: .window, zoom: 1.4) {
                window(counting(real()), .timeline)
            },
            Board(name: "08c-zoom-80-rastreamento", size: windowSize, chrome: .window, zoom: 0.8) { window(real()) },
            Board(name: "09a-mes-atual", size: windowSize, chrome: .window) { window(sample()) },
            Board(name: "09b-mes-passado", size: windowSize, chrome: .window) {
                window(sample(), .tracking, TrackingView(month: monthsAgo(1)))
            },
            Board(name: "09c-mes-vazio", size: windowSize, chrome: .window) {
                window(sample(), .tracking, TrackingView(month: monthsAgo(3)))
            },
            Board(name: "09d-com-tempo", size: windowSize, chrome: .window) {
                window(sample(), .tracking, TrackingView(month: monthsAgo(1), withTimeOnly: true))
            },
            Board(name: "09e-com-tempo-mes-vazio", size: windowSize, chrome: .window) {
                window(sample(), .tracking, TrackingView(month: monthsAgo(3), withTimeOnly: true))
            },
            Board(name: "09f-tarefa-sem-tempo-no-mes", size: windowSize, chrome: .window) {
                let store = sample()
                let task = try! store.context.fetch(FetchDescriptor<TaskItem>()).first { $0.name.hasPrefix("PIN-180") }!
                return window(store, .tracking, TrackingView(initialSelection: .task(task)))
            },
            Board(name: "09g-mes-zoom-140", size: CGSize(width: windowSize.width * 1.4, height: windowSize.height * 1.4), chrome: .window, zoom: 1.4) {
                window(sample())
            },
            // README screenshots: invented data only, never a copy of the real store.
            Board(name: "readme-1-menu-da-barra", size: popoverSize, chrome: .popover) { popover(sample()) },
            Board(name: "readme-2-rastreamento", size: windowSize, chrome: .window) { window(sample()) },
            Board(name: "readme-3-linha-do-tempo", size: windowSize, chrome: .window) { window(sample(), .timeline) },
            Board(name: "readme-4-relatorios", size: windowSize, chrome: .window) { window(sample(), .reports) },
            Board(name: "readme-5-editar-pasta", size: folderSize, chrome: .popover) {
                let store = sample()
                return AnyView(FolderEditor(folder: folder(store, "November")).stored(store))
            },
            Board(name: "06a-preferencias", size: CGSize(width: 500, height: 0), chrome: .window) {
                AnyView(SettingsView(setup: .init(cli: true, hooks: true, mcp: true, skill: true)).stored(sample()))
            },
            Board(name: "06c-preferencias-pausa-personalizada", size: CGSize(width: 500, height: 0), chrome: .window) {
                AnyView(SettingsView(setup: .init(cli: true, hooks: true, mcp: true, skill: true), customPause: true).stored(sample()))
            },
            Board(name: "06b-preferencias-falta-instalar-e-erro", size: CGSize(width: 500, height: 0), chrome: .window) {
                let store = sample()
                store.serverError = "Address already in use"
                return AnyView(SettingsView(setup: .init(cli: false, hooks: false, mcp: true, skill: false)).stored(store))
            },
        ]
    }

    static func empty() -> TimerStore {
        let config = ModelConfiguration(UUID().uuidString, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        let container = try! ModelContainer(for: timeCounterSchema, configurations: config)
        return TimerStore(container: container)
    }

    static func sample() -> TimerStore {
        let store = empty()
        SampleData.seed(store)
        return store
    }

    /// A throwaway copy of the real store, so boards show real data and their changes never reach it.
    static func real() -> TimerStore {
        let files = FileManager.default
        let source = IPC.directory.appending(path: "TimeCounter.store")
        let copy = files.temporaryDirectory.appending(path: "timecounter-board-\(UUID().uuidString)")
        try! files.createDirectory(at: copy, withIntermediateDirectories: true)
        for suffix in ["", "-wal", "-shm"] where files.fileExists(atPath: source.path + suffix) {
            try! files.copyItem(atPath: source.path + suffix, toPath: copy.appending(path: "TimeCounter.store").path + suffix)
        }
        let config = ModelConfiguration(url: copy.appending(path: "TimeCounter.store"), cloudKitDatabase: .none)
        return TimerStore(container: try! ModelContainer(for: timeCounterSchema, configurations: config))
    }

    static func monthsAgo(_ months: Int) -> Date {
        Calendar.current.date(byAdding: .month, value: -months, to: .now)!
    }

    static func project(_ store: TimerStore, _ name: String) -> Project {
        store.projects.first { $0.name == name }!
    }

    static func folder(_ store: TimerStore, _ prefix: String) -> TaskFolder {
        store.projects.flatMap { $0.folders ?? [] }.first { $0.name.hasPrefix(prefix) }!
    }
}

private extension View {
    func stored(_ store: TimerStore) -> some View {
        environment(store).modelContainer(store.container)
    }
}

/// Snapshot windows can't truly activate the app, and inactive apps draw prominent buttons grey.
private func pretendAppIsActive() {
    let original = class_getInstanceMethod(NSApplication.self, #selector(getter: NSApplication.isActive))!
    let replacement = imp_implementationWithBlock({ (_: NSApplication) in true } as @convention(block) (NSApplication) -> Bool)
    method_setImplementation(original, replacement)
}

private final class KeyWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
    override var isKeyWindow: Bool { true }
    override var isMainWindow: Bool { true }
}

/// Messy sample data for the states real data doesn't have: several projects, long names, a project without
/// folder or rate, overlapping entries and one that crosses midnight.
enum SampleData {
    static func seed(_ store: TimerStore) {
        let context = store.context
        let now = Date.now
        let calendar = Calendar.current

        func day(_ daysAgo: Int, _ hour: Int, _ minute: Int) -> Date {
            let base = calendar.date(byAdding: .day, value: -daysAgo, to: now)!
            return calendar.date(bySettingHour: hour, minute: minute, second: 0, of: base)!
        }

        let pinecrest = Project(name: "Pinecrest", colorName: "blue", hourlyRate: 80, folderPath: "/Users/you/Projects/pinecrest")
        let greenfield = Project(name: "Greenfield", colorName: "green", hourlyRate: 95, folderPath: "/Users/you/Projects/greenfield")
        let fleet = Project(name: "Valley Farmers Cooperative Vehicle Fleet", colorName: "orange", hourlyRate: 80)
        let bakery = Project(name: "Sunrise Bakery", colorName: "pink")
        [pinecrest, greenfield, fleet, bakery].forEach(context.insert)
        let november = TaskFolder(name: "November 2026", project: pinecrest)
        let october = TaskFolder(name: "October 2026", project: pinecrest)
        [november, october].forEach(context.insert)

        func task(_ name: String, _ project: Project, _ folder: TaskFolder? = nil, _ entries: [(Date, Date, EntrySource)]) -> TaskItem {
            let task = TaskItem(name: name, project: project, folder: folder)
            context.insert(task)
            for (start, end, source) in entries {
                context.insert(TimeEntry(start: start, end: end, source: source, task: task))
            }
            return task
        }

        let metas = task("PIN-214 Goals screen", pinecrest, november, [
            (day(1, 14, 10), day(1, 17, 42), .claude),
            (day(2, 9, 30), day(2, 11, 5), .manual),
        ])
        _ = task("Weekly meeting", pinecrest, november, [
            (day(1, 15, 0), day(1, 16, 0), .manual),
            (day(36, 15, 0), day(36, 16, 0), .manual),
        ])
        _ = task("PIN-180 Sign-up flow", pinecrest, nil, [
            (day(34, 9, 0), day(34, 12, 30), .claude),
            (day(38, 14, 0), day(38, 17, 10), .manual),
        ])
        _ = task("PIN-198 Export the statement as a PDF with the month's transactions and balance", pinecrest, october, [
            (day(3, 22, 40), day(2, 1, 30), .claude),
            (day(5, 10, 0), day(5, 12, 30), .claude),
        ])
        _ = task("Fix map filters that disappear when switching tabs in Safari and Chrome", greenfield, nil, [
            (day(0, 8, 30), day(0, 10, 0), .claude),
            (day(1, 10, 0), day(1, 12, 15), .claude),
        ])
        _ = task("Payments API integration", greenfield, nil, [
            (day(4, 13, 0), day(4, 18, 30), .manual),
        ])
        _ = task("Mileage report", fleet, nil, [
            (day(2, 14, 0), day(2, 15, 45), .manual),
        ])
        _ = task("Landing page", bakery, nil, [
            (day(4, 9, 0), day(4, 10, 30), .manual),
        ])

        func usage(_ provider: String, _ model: String, _ daysAgo: Int, _ project: Project, input: Int, output: Int, cached: Int = 0, folder: String? = nil) {
            let row = AIUsage(provider: provider, model: model, day: calendar.startOfDay(for: day(daysAgo, 12, 0)),
                              folder: folder ?? project.folderPath ?? "", project: folder == nil ? project : nil)
            row.inputTokens = input
            row.outputTokens = output
            row.cachedTokens = cached
            context.insert(row)
        }
        usage("Claude Code", "claude-opus-5-5", 1, pinecrest, input: 1_840, output: 612_300, cached: 118_400_000)
        usage("Claude Code", "claude-opus-5-5", 2, pinecrest, input: 960, output: 344_120, cached: 71_200_000)
        usage("Claude Code", "claude-opus-5-5", 5, pinecrest, input: 1_210, output: 401_880, cached: 88_900_000)
        usage("Claude Code", "claude-haiku-5-5", 1, pinecrest, input: 3_400, output: 61_200, cached: 940_000)
        usage("Codex", "gpt-5-codex", 2, pinecrest, input: 318_400, output: 52_700, cached: 1_260_000)
        usage("Cursor", "", 3, pinecrest, input: 85_000, output: 0)
        usage("Claude Code", "claude-sonnet-5-5", 0, greenfield, input: 2_100, output: 228_400, cached: 39_800_000)
        usage("Claude Code", "claude-sonnet-5-5", 1, greenfield, input: 1_300, output: 196_900, cached: 31_100_000)
        usage("Windsurf Cascade Enterprise", "", 4, bakery, input: 0, output: 0)
        usage("Claude Code", "claude-opus-5-5", 1, pinecrest, input: 700, output: 152_000, cached: 30_400_000, folder: "/Users/you/Projects/scratch")

        let running = TimeEntry(start: now.addingTimeInterval(-(85 * 60 + 7)), source: .claude, task: metas)
        running.lastActivity = now
        context.insert(running)
        store.save()
    }
}
#endif

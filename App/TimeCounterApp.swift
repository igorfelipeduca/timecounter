import AppKit
import SwiftData
import SwiftUI

@main
struct TimeCounterApp: App {
    private let container: ModelContainer
    @State private var store: TimerStore

    init() {
        #if DEBUG
        let snapshots = Snapshots.requestedDirectory
        #else
        let snapshots: URL? = nil
        #endif
        // The snapshot boards pick their language with launch arguments and leave the saved one alone.
        if snapshots == nil { AppLanguage.applySaved() }
        let config = snapshots == nil
            ? ModelConfiguration(url: IPC.directory.appending(path: "TimeCounter.store"))
            : ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        do {
            container = try ModelContainer(for: timeCounterSchema, configurations: config)
        } catch {
            fatalError("Couldn't open TimeCounter's data: \(error)")
        }
        let store = TimerStore(container: container)
        _store = State(initialValue: store)
        #if DEBUG
        if let snapshots {
            Snapshots.render(to: snapshots)
            return
        }
        #endif
        store.startTicking()
        store.startServer()
        store.startReadingUsage()
        // Keeps the agents' skill in step with this version once the command is installed.
        if ClaudeSetup.status().cli && !AgentSkill.isInstalled { try? AgentSkill.install() }
        // The menu's ⌘+ needs Shift on most layouts; ⌘= is the same key without it.
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
                  event.charactersIgnoringModifiers == "=" else { return event }
            MainActor.assumeIsolated { Zoom.shared.step(1) }
            return nil
        }
    }

    var body: some Scene {
        Window("TimeCounter", id: "main") {
            MainView()
                .zoomedRoot(controls: false)
                .environment(\.locale, appLocale)
        }
        .modelContainer(container)
        .environment(store)
        .defaultSize(width: 1000, height: 640)
        .commands {
            CommandGroup(after: .toolbar) {
                Button("Make Text Bigger") { Zoom.shared.step(1) }
                    .keyboardShortcut("+")
                    .disabled(Zoom.shared.scale >= Zoom.range.upperBound)
                Button("Make Text Smaller") { Zoom.shared.step(-1) }
                    .keyboardShortcut("-")
                    .disabled(Zoom.shared.scale <= Zoom.range.lowerBound)
                Button("Actual Size") { Zoom.shared.scale = 1 }
                    .keyboardShortcut("0")
                    .disabled(Zoom.shared.scale == 1)
                Divider()
            }
        }

        MenuBarExtra {
            MenuBarView()
                .zoomedRoot()
                .environment(\.locale, appLocale)
        } label: {
            MenuBarLabel(store: store)
        }
        .menuBarExtraStyle(.window)
        .modelContainer(container)
        .environment(store)

        Settings {
            SettingsView()
                .zoomedRoot()
                .environment(\.locale, appLocale)
        }
        .environment(store)
    }
}

import SwiftUI

struct SettingsView: View {
    @Environment(TimerStore.self) private var store
    @State private var setup: ClaudeSetup.Status
    @State private var setupError: String?
    @AppStorage("currency") private var currency = Currency.code
    /// Whether the auto-pause menu is on "Custom", which shows the minutes field.
    @State private var customPause: Bool?

    static let pausePresets = [5, 10, 15, 30, 60]

    /// `customPause` lets the snapshot boards show the minutes field without changing the saved setting.
    init(setup: ClaudeSetup.Status? = nil, customPause: Bool? = nil) {
        _setup = State(initialValue: setup ?? ClaudeSetup.status())
        _customPause = State(initialValue: customPause)
    }

    var body: some View {
        @Bindable var store = store
        Form {
            if let error = store.serverError {
                Section {
                    ProblemBanner(
                        title: "Claude can't reach TimeCounter",
                        detail: error,
                        actionTitle: "Try Again",
                        action: { store.startServer() }
                    )
                }
            }
            Section {
                Picker("Language", selection: Binding(get: { AppLanguage.current }, set: AppLanguage.switchTo)) {
                    ForEach(AppLanguage.allCases) { Text(verbatim: $0.name).tag($0) }
                }
                Picker("Currency", selection: $currency) {
                    ForEach(Currency.choices, id: \.self) { Text(verbatim: Currency.name($0)).tag($0) }
                }
            } footer: {
                Text("TimeCounter reopens to change the language. Changing the currency relabels amounts without converting them.")
                    .font(.zoomed(.subheadline))
                    .foregroundStyle(.secondary)
            }
            Section {
                Picker("Pause on its own after", selection: pauseChoice) {
                    ForEach(Self.pausePresets, id: \.self) { Text("\($0) min").tag(Int?.some($0)) }
                    Divider()
                    Text("Custom").tag(Int?.none)
                }
                if isCustomPause {
                    LabeledContent("Minutes without activity") {
                        HStack(spacing: Theme.Space.s) {
                            TextField("Minutes", value: pauseMinutes, format: .number)
                                .labelsHidden()
                                .multilineTextAlignment(.trailing)
                                .frame(width: Zoom.size(56))
                            Stepper("Minutes", value: pauseMinutes, in: Self.pauseRange)
                                .labelsHidden()
                        }
                    }
                }
            } footer: {
                Text("Pauses when Claude goes this long without activity, and the time counts up to the last activity. Timers you start by hand never pause on their own.")
                    .font(.zoomed(.subheadline))
                    .foregroundStyle(.secondary)
            }
            Section("AI Agents") {
                StatusRow(title: "timecounter command", ok: setup.cli, detail: ClaudeSetup.linkURL.path)
                StatusRow(title: "Hooks (automatic play and pause)", ok: setup.hooks, detail: "~/.claude/settings.json")
                StatusRow(title: "MCP server (task names)", ok: setup.mcp, detail: "claude mcp add")
                StatusRow(title: "TimeCounter skill", ok: setup.skill, detail: agentNames)
                if !setup.isComplete {
                    HStack {
                        Spacer()
                        Button("Install Command and Connect to Agents", action: install)
                            .buttonStyle(.glassProminent)
                    }
                }
                if let setupError {
                    Label(setupError, systemImage: "exclamationmark.circle.fill")
                        .foregroundStyle(.red)
                        .font(.zoomed(.subheadline))
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: Zoom.size(500))
        .onAppear { setup = ClaudeSetup.status() }
    }

    private static let pauseRange = 1...240

    private var isCustomPause: Bool {
        customPause ?? !Self.pausePresets.contains(store.idleMinutes)
    }

    /// The menu's choice: a preset's minutes, or nil for "Custom".
    private var pauseChoice: Binding<Int?> {
        Binding(
            get: { isCustomPause ? nil : store.idleMinutes },
            set: { minutes in
                customPause = minutes == nil
                if let minutes { store.idleMinutes = minutes }
            }
        )
    }

    /// Typed minutes, kept inside `pauseRange`.
    private var pauseMinutes: Binding<Int> {
        Binding(
            get: { store.idleMinutes },
            set: { store.idleMinutes = min(max($0, Self.pauseRange.lowerBound), Self.pauseRange.upperBound) }
        )
    }

    /// "Claude Code, Codex and Cursor": the agents found on this Mac.
    private var agentNames: String {
        let names = AgentSkill.installedAgents.map(\.name)
        guard !names.isEmpty else { return String(localized: "no agents found") }
        return names.formatted(.list(type: .and).locale(appLocale))
    }

    private func install() {
        do {
            try ClaudeSetup.install(helper: Bundle.main.bundleURL.appending(path: "Contents/Helpers/timecounter"))
            setupError = nil
        } catch {
            setupError = "\(error)"
        }
        setup = ClaudeSetup.status()
    }

    private struct StatusRow: View {
        let title: LocalizedStringKey
        let ok: Bool
        let detail: String

        var body: some View {
            LabeledContent {
                Label(ok ? "Connected" : "Not installed", systemImage: ok ? "checkmark.circle.fill" : "circle.dashed")
                    .foregroundStyle(ok ? AnyShapeStyle(.green) : AnyShapeStyle(.secondary))
            } label: {
                Text(title)
                Text(detail).font(.zoomed(.caption)).foregroundStyle(.secondary)
            }
        }
    }
}

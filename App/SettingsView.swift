import SwiftUI

struct SettingsView: View {
    @Environment(TimerStore.self) private var store
    @State private var setup: ClaudeSetup.Status
    @State private var setupError: String?
    /// Whether the auto-pause menu is on "Personalizado", which shows the minutes field.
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
                        title: "O Claude não consegue falar com o TimeCounter",
                        detail: error,
                        actionTitle: "Tentar de novo",
                        action: { store.startServer() }
                    )
                }
            }
            Section {
                Picker("Pausar sozinho depois de", selection: pauseChoice) {
                    ForEach(Self.pausePresets, id: \.self) { Text("\($0) min").tag(Int?.some($0)) }
                    Divider()
                    Text("Personalizado").tag(Int?.none)
                }
                if isCustomPause {
                    LabeledContent("Minutos sem atividade") {
                        HStack(spacing: Theme.Space.s) {
                            TextField("Minutos", value: pauseMinutes, format: .number)
                                .labelsHidden()
                                .multilineTextAlignment(.trailing)
                                .frame(width: Zoom.size(56))
                            Stepper("Minutos", value: pauseMinutes, in: Self.pauseRange)
                                .labelsHidden()
                        }
                    }
                }
            } footer: {
                Text("Pausa quando o Claude fica esse tempo sem atividade, e o tempo conta até a última atividade. Timers que você inicia à mão nunca pausam sozinhos.")
                    .font(.zoomed(.subheadline))
                    .foregroundStyle(.secondary)
            }
            Section("Agentes de IA") {
                StatusRow(title: "Comando timecounter", ok: setup.cli, detail: ClaudeSetup.linkURL.path)
                StatusRow(title: "Hooks (play e pausa automáticos)", ok: setup.hooks, detail: "~/.claude/settings.json")
                StatusRow(title: "Servidor MCP (nome das tarefas)", ok: setup.mcp, detail: "claude mcp add")
                StatusRow(title: "Skill do TimeCounter", ok: setup.skill, detail: agentNames)
                if !setup.isComplete {
                    HStack {
                        Spacer()
                        Button("Instalar comando e conectar aos agentes", action: install)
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

    /// The menu's choice: a preset's minutes, or nil for "Personalizado".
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

    /// "Claude Code, Codex e Cursor": the agents found on this Mac.
    private var agentNames: String {
        let names = AgentSkill.installedAgents.map(\.name)
        guard let last = names.last else { return "nenhum agente encontrado" }
        return names.count == 1 ? last : names.dropLast().joined(separator: ", ") + " e " + last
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
        let title: String
        let ok: Bool
        let detail: String

        var body: some View {
            LabeledContent {
                Label(ok ? "Conectado" : "Falta instalar", systemImage: ok ? "checkmark.circle.fill" : "circle.dashed")
                    .foregroundStyle(ok ? AnyShapeStyle(.green) : AnyShapeStyle(.secondary))
            } label: {
                Text(title)
                Text(detail).font(.zoomed(.caption)).foregroundStyle(.secondary)
            }
        }
    }
}

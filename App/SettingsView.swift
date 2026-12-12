import SwiftUI

struct SettingsView: View {
    @Environment(TimerStore.self) private var store
    @State private var setup: ClaudeSetup.Status
    @State private var setupError: String?

    init(setup: ClaudeSetup.Status? = nil) {
        _setup = State(initialValue: setup ?? ClaudeSetup.status())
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
                Stepper(value: $store.idleMinutes, in: 1...120) {
                    Text("Pausar sozinho após \(store.idleMinutes) min sem atividade do Claude")
                }
            } footer: {
                Text("O tempo conta até a última atividade. Timers que você inicia à mão nunca pausam sozinhos.")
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

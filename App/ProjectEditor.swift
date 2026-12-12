import SwiftData
import SwiftUI

/// Sheet to create or edit a project: name, colour, hourly rate and the folder Claude works in.
struct ProjectEditor: View {
    enum Target: Identifiable {
        case new
        case edit(Project)

        var id: String {
            switch self {
            case .new: "new"
            case let .edit(project): "edit-\(project.persistentModelID.hashValue)"
            }
        }
    }

    struct Draft {
        var name = ""
        var colorName = "blue"
        var hourlyRate: Decimal = 0
        var folderPath: String?
    }

    let target: Target
    @Environment(TimerStore.self) private var store
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \Project.name) private var projects: [Project]
    @State private var draft: Draft
    @State private var confirmingDelete = false

    init(target: Target, draft: Draft? = nil) {
        self.target = target
        switch target {
        case .new:
            _draft = State(initialValue: draft ?? Draft())
        case let .edit(project):
            _draft = State(initialValue: draft ?? Draft(
                name: project.name, colorName: project.colorName,
                hourlyRate: project.hourlyRate, folderPath: project.folderPath
            ))
        }
    }

    var body: some View {
        let editing: Project? = if case let .edit(project) = target { project } else { nil }
        let others = projects.filter { $0 != editing }
        let name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let duplicateName = others.contains { $0.name.caseInsensitiveCompare(name) == .orderedSame }
        let folderOwner = draft.folderPath.flatMap { folder in others.first { $0.folderPath == folder } }
        let folderMissing = draft.folderPath.map { !FileManager.default.fileExists(atPath: $0) } ?? false
        let canSave = !name.isEmpty && !duplicateName && folderOwner == nil

        VStack(alignment: .leading, spacing: Theme.Space.l) {
            Text(editing == nil ? "Novo projeto" : "Editar projeto").font(.zoomed(.title2))
            Form {
                Section {
                    TextField("Nome", text: $draft.name, prompt: Text("Ex: Pinecrest"))
                    if duplicateName {
                        Warning(text: "Já existe um projeto com esse nome. O Claude procura projetos pelo nome.", isError: true)
                    }
                    LabeledContent("Cor") {
                        ProjectColorPicker(selection: $draft.colorName)
                    }
                    TextField("Valor por hora", value: $draft.hourlyRate, format: .currency(code: "BRL").locale(ptBR))
                }
                Section {
                    LabeledContent("Pasta") {
                        HStack(spacing: Theme.Space.s) {
                            Text(draft.folderPath.map(abbreviated) ?? "Nenhuma")
                                .foregroundStyle(draft.folderPath == nil ? .tertiary : .secondary)
                                .lineLimit(1)
                                .truncationMode(.head)
                            Button(draft.folderPath == nil ? "Escolher…" : "Trocar…") {
                                if let folder = chooseFolder() { draft.folderPath = folder }
                            }
                            .buttonStyle(.glass)
                            if draft.folderPath != nil {
                                Button("Remover pasta", systemImage: "xmark") { draft.folderPath = nil }
                                    .labelStyle(.iconOnly)
                                    .buttonStyle(.glass)
                                    .buttonBorderShape(.circle)
                                    .help("Remover pasta")
                            }
                        }
                    }
                    if let folderOwner {
                        Warning(text: "Essa pasta já está ligada a \(folderOwner.name).", isError: true)
                    } else if folderMissing {
                        Warning(text: "Pasta não encontrada. Se ela fica num disco externo, conecte o disco.", isError: false)
                    }
                } footer: {
                    Text("Quando o Claude trabalha nessa pasta ou dentro dela, o TimeCounter conta o tempo neste projeto.")
                        .font(.zoomed(.subheadline))
                        .foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)

            HStack {
                if let editing {
                    Button("Apagar projeto", role: .destructive) {
                        if editing.total(at: store.now) > 0 { confirmingDelete = true } else { delete(editing) }
                    }
                    .buttonStyle(.glass)
                    .foregroundStyle(.red)
                }
                Spacer()
                Button("Cancelar", role: .cancel) { dismiss() }
                    .buttonStyle(.glass)
                    .keyboardShortcut(.cancelAction)
                Button("OK") { save(editing) }
                    .buttonStyle(.glassProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canSave)
            }
        }
        .padding(Theme.Space.xl)
        .frame(width: Zoom.size(520))
        .zoomedControls()
        .confirmationDialog(
            "Apagar \(editing?.name ?? "") e \(editing?.total(at: store.now).short ?? "") registradas?",
            isPresented: $confirmingDelete
        ) {
            Button("Apagar", role: .destructive) { if let editing { delete(editing) } }
        }
    }

    private func save(_ editing: Project?) {
        let project = editing ?? Project(name: "")
        if editing == nil { context.insert(project) }
        project.name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        project.colorName = draft.colorName
        project.hourlyRate = draft.hourlyRate
        project.folderPath = draft.folderPath
        store.save()
        dismiss()
    }

    private func delete(_ project: Project) {
        context.delete(project)
        store.save()
        dismiss()
    }

    private func abbreviated(_ path: String) -> String {
        (path as NSString).abbreviatingWithTildeInPath
    }

    private struct Warning: View {
        let text: String
        let isError: Bool

        var body: some View {
            Label(text, systemImage: isError ? "exclamationmark.circle.fill" : "exclamationmark.triangle.fill")
                .font(.zoomed(.subheadline))
                .foregroundStyle(isError ? .red : .orange)
        }
    }
}

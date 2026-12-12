import SwiftData
import SwiftUI

/// Popover for a folder in the tree. Changes apply as they're made; an emptied name is never saved.
struct FolderEditor: View {
    @Bindable var folder: TaskFolder
    @Environment(TimerStore.self) private var store
    @Query(sort: \Project.name) private var projects: [Project]
    @State private var name = ""

    private static let rateFormat = Decimal.FormatStyle.number.precision(.fractionLength(2)).locale(ptBR)

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            Text("Editar pasta")
                .font(.zoomed(.headline))
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: Theme.Space.m, verticalSpacing: Theme.Space.m) {
                GridRow {
                    label("Nome")
                    TextField("Nome", text: $name, axis: .vertical)
                        .lineLimit(1...3)
                }
                GridRow {
                    label("Projeto")
                    Picker("Projeto", selection: project) {
                        ForEach(projects) { Text($0.name).tag(Optional($0)) }
                    }
                }
                GridRow(alignment: .top) {
                    label("Cor")
                    ProjectColorPicker(selection: color, perRow: 6)
                }
                Divider()
                    .gridCellColumns(2)
                GridRow {
                    label("Cobrança")
                    Picker("Cobrança", selection: $folder.isBillable) {
                        Text("Cobrável").tag(true)
                        Text("Não cobrável").tag(false)
                    }
                }
                GridRow {
                    label("Valor por hora")
                    HStack(spacing: Theme.Space.xs) {
                        Text("R$")
                            .foregroundStyle(.secondary)
                        // Empty uses the project's rate, shown as the prompt.
                        TextField("Valor por hora", value: $folder.hourlyRate, format: Self.rateFormat, prompt: Text((folder.project?.hourlyRate ?? 0).formatted(Self.rateFormat)))
                            .frame(width: Zoom.size(90))
                    }
                    .disabled(!folder.isBillable)
                }
            }
            .labelsHidden()
        }
        .padding(Theme.Space.l)
        .frame(width: Zoom.size(320))
        .onAppear { name = folder.name }
        .onChange(of: name) { _, typed in
            let clean = typed.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
            if !clean.isEmpty { folder.name = clean }
        }
        .onDisappear { store.save() }
    }

    private func label(_ text: String) -> some View {
        Text(text)
            .foregroundStyle(.secondary)
            .gridColumnAlignment(.trailing)
    }

    private var project: Binding<Project?> {
        Binding(get: { folder.project }, set: { if let target = $0 { folder.move(to: target) } })
    }

    private var color: Binding<String> {
        Binding(get: { folder.shownColorName }, set: { folder.colorName = $0 })
    }
}

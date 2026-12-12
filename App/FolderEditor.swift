import SwiftData
import SwiftUI

/// Popover for a folder in the tree. Changes apply as they're made; an emptied name is never saved.
struct FolderEditor: View {
    @Bindable var folder: TaskFolder
    @Environment(TimerStore.self) private var store
    @Query(sort: \Project.name) private var projects: [Project]
    @State private var name = ""

    private static let rateFormat = Decimal.FormatStyle.number.precision(.fractionLength(2)).locale(appLocale)

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            Text("Edit Folder")
                .font(.zoomed(.headline))
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: Theme.Space.m, verticalSpacing: Theme.Space.m) {
                GridRow {
                    label("Name")
                    TextField("Name", text: $name, axis: .vertical)
                        .lineLimit(1...3)
                }
                GridRow {
                    label("Project")
                    Picker("Project", selection: project) {
                        ForEach(projects) { Text($0.name).tag(Optional($0)) }
                    }
                }
                GridRow(alignment: .top) {
                    label("Color")
                    ProjectColorPicker(selection: color, perRow: 6)
                }
                Divider()
                    .gridCellColumns(2)
                GridRow {
                    label("Billing")
                    Picker("Billing", selection: $folder.isBillable) {
                        Text("Billable").tag(true)
                        Text("Not billable").tag(false)
                    }
                }
                GridRow {
                    label("Hourly rate")
                    HStack(spacing: Theme.Space.xs) {
                        Text(Currency.symbol())
                            .foregroundStyle(.secondary)
                        // Empty uses the project's rate, shown as the prompt.
                        TextField("Hourly rate", value: $folder.hourlyRate, format: Self.rateFormat, prompt: Text((folder.project?.hourlyRate ?? 0).formatted(Self.rateFormat)))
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

    private func label(_ text: LocalizedStringKey) -> some View {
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

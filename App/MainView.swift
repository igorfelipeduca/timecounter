import SwiftData
import SwiftUI

enum Screen: Hashable {
    case tracking, timeline, reports
}

/// Main window: Rastreamento, Linha do tempo and Relatórios in the sidebar, with the player at its bottom.
struct MainView: View {
    @State private var screen: Screen?
    /// The snapshot boards put a screen in a given state here; the app leaves it nil.
    private let boardDetail: AnyView?

    init(initialScreen: Screen = .tracking, boardDetail: AnyView? = nil) {
        _screen = State(initialValue: initialScreen)
        self.boardDetail = boardDetail
    }

    var body: some View {
        NavigationSplitView {
            List(selection: $screen) {
                Label("Rastreamento", systemImage: "play.square.stack").tag(Screen.tracking).font(.zoomed(.body))
                Label("Linha do tempo", systemImage: "calendar.day.timeline.left").tag(Screen.timeline).font(.zoomed(.body))
                Label("Relatórios", systemImage: "chart.bar.xaxis").tag(Screen.reports).font(.zoomed(.body))
            }
            .navigationSplitViewColumnWidth(min: Zoom.size(170), ideal: Zoom.size(190), max: Zoom.size(240))
            .safeAreaInset(edge: .bottom) { MiniPlayer() }
        } detail: {
            if let boardDetail {
                boardDetail
            } else {
                switch screen ?? .tracking {
                case .tracking: TrackingView()
                case .timeline: TimelineScreen()
                case .reports: ReportView()
                }
            }
        }
        .frame(minWidth: Zoom.size(940), minHeight: Zoom.size(520))
    }
}

enum TreeItem: Hashable {
    case project(Project)
    case folder(TaskFolder)
    case task(TaskItem)

    var modelID: PersistentIdentifier {
        switch self {
        case let .project(project): project.persistentModelID
        case let .folder(folder): folder.persistentModelID
        case let .task(task): task.persistentModelID
        }
    }

    // Written out because the compiler doesn't see TaskFolder's @Model Hashable conformance when synthesizing these.
    static func == (lhs: TreeItem, rhs: TreeItem) -> Bool { lhs.modelID == rhs.modelID }
    func hash(into hasher: inout Hasher) { hasher.combine(modelID) }
}

/// Rastreamento: projects › folders › tasks on the left, the entries of what's selected (or of the last 30 days) on the right.
struct TrackingView: View {
    @Environment(TimerStore.self) private var store
    @Environment(\.modelContext) private var context
    @Query(sort: \Project.name) private var projects: [Project]
    @Query(sort: \TimeEntry.start, order: .reverse) private var entries: [TimeEntry]
    @State private var selection: TreeItem?
    @State private var recentOnly = false

    init(initialSelection: TreeItem? = nil) {
        _selection = State(initialValue: initialSelection)
    }

    @State private var collapsedProjects: Set<PersistentIdentifier> = []
    @State private var expandedFolders: Set<PersistentIdentifier> = []
    @State private var projectEditor: ProjectEditor.Target?
    @State private var entryEditor: EntryEditor.Target?
    @State private var naming: Naming?
    @State private var editingFolder: TaskFolder?
    @State private var newName = ""
    @State private var deleting: TreeItemOrEntry?

    private var recentStart: Date { store.now.addingTimeInterval(-30 * 86_400) }

    var body: some View {
        Group {
            if projects.isEmpty {
                EmptyState(
                    title: "Nenhum projeto ainda",
                    systemImage: "folder",
                    message: "Crie um projeto para cada cliente e ligue a pasta onde você trabalha com o Claude."
                ) {
                    Button("Novo projeto") { projectEditor = .new }
                        .buttonStyle(.glassProminent)
                }
            } else {
                // A fixed tree keeps sidebar + tree + entries inside the window's minimum width.
                HStack(spacing: 0) {
                    tree
                        .frame(width: Zoom.size(300))
                    Divider()
                    entriesPane
                        .frame(minWidth: Zoom.size(440))
                }
            }
        }
        .navigationTitle("Registros")
        .navigationSubtitle(subtitle)
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Picker("Mostrar", selection: $recentOnly) {
                    Text("Todas").tag(false)
                    Text("Recentes").tag(true)
                }
                .pickerStyle(.segmented)
                // The toolbar keeps its height at every zoom, so a large segmented control sits off-centre in it.
                .controlSize(.regular)
                .buttonBorderShape(.capsule)
                .help("Recentes: tarefas com tempo nos últimos 30 dias")
            }
            ToolbarItem(placement: .navigation) {
                Menu {
                    Button("Novo projeto…") { projectEditor = .new }
                    Button("Nova pasta…") { newFolder(in: selectedProject ?? projects[0]) }
                        .disabled(projects.isEmpty)
                    Button("Nova tarefa…") { ask(.newTask(selectedProject ?? projects[0], selectedFolder)) }
                        .disabled(projects.isEmpty)
                } label: {
                    Label("Novo", systemImage: "plus")
                        .foregroundStyle(.tint)
                }
                .help("Novo projeto, pasta ou tarefa")
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    if case let .task(task) = selection { entryEditor = .new(task) }
                } label: {
                    Label("Adicionar registro", systemImage: "plus.circle")
                        .foregroundStyle(.tint)
                        .imageScale(.large)
                }
                // The toolbar's own glass fits a lone icon narrower than tall at the large control size.
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .controlSize(.extraLarge)
                .disabled(selectedTask == nil)
                .help(selectedTask == nil ? "Escolha uma tarefa pra adicionar um registro" : "Adicionar registro")
            }
            .sharedBackgroundVisibility(.hidden)
        }
        .sheet(item: $projectEditor) { ProjectEditor(target: $0) }
        .sheet(item: $entryEditor) { EntryEditor(target: $0) }
        .alert(naming?.title ?? "", isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } })) {
            TextField("Nome", text: $newName)
            Button(naming?.isRename == true ? "Salvar" : "Criar") { saveName() }
            Button("Cancelar", role: .cancel) {}
        }
        .confirmationDialog(
            deleting?.question(at: store.now) ?? "",
            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })
        ) {
            Button("Apagar", role: .destructive) {
                if let deleting { remove(deleting) }
            }
        }
    }

    // MARK: Tree

    private var tree: some View {
        let now = store.now
        return List(selection: $selection) {
            ForEach(projects.filter { !recentOnly || isRecent($0.tasks ?? []) }) { project in
                DisclosureGroup(isExpanded: expansion(project.persistentModelID, in: $collapsedProjects, inverted: true)) {
                    ForEach(project.folderList.filter { !recentOnly || isRecent($0.tasks ?? []) }) { folder in
                        DisclosureGroup(isExpanded: expansion(folder.persistentModelID, in: $expandedFolders)) {
                            ForEach(visible(folder.taskList)) { taskRow($0) }
                        } label: {
                            TreeRow(systemImage: "folder.fill", color: Theme.projectColor(folder.shownColorName), name: folder.name, total: folder.total(at: now))
                                .tag(TreeItem.folder(folder))
                                .listRowSeparator(.hidden)
                                .popover(isPresented: Binding(get: { editingFolder == folder }, set: { if !$0 { editingFolder = nil } }), arrowEdge: .trailing) {
                                    FolderEditor(folder: folder)
                                }
                                .contextMenu {
                                    Button("Editar pasta…") { editingFolder = folder }
                                    Button("Nova tarefa…") { ask(.newTask(project, folder)) }
                                    Divider()
                                    Button("Apagar pasta…", role: .destructive) { deleting = .item(.folder(folder)) }
                                }
                        }
                    }
                    ForEach(visible(project.looseTasks)) { taskRow($0) }
                } label: {
                    TreeRow(systemImage: "folder.fill", color: Theme.projectColor(project.colorName), name: project.name, total: project.total(at: now), isProject: true)
                        .tag(TreeItem.project(project))
                        .listRowSeparator(.hidden)
                        .contextMenu {
                            Button("Editar projeto…") { projectEditor = .edit(project) }
                            Button("Nova pasta…") { newFolder(in: project) }
                            Button("Nova tarefa…") { ask(.newTask(project, nil)) }
                            Divider()
                            Button("Apagar projeto…", role: .destructive) { deleting = .item(.project(project)) }
                        }
                }
            }
        }
        // The window's list keeps a fixed row height and ignores the rows' own padding.
        .environment(\.defaultMinListRowHeight, Zoom.size(32))
    }

    private func taskRow(_ task: TaskItem) -> some View {
        TaskTreeRow(task: task, now: store.now)
            .tag(TreeItem.task(task))
            .listRowSeparator(.hidden)
            .contextMenu {
                Button(task.isRunning ? "Parar" : "Iniciar") { store.toggle(task) }
                Button("Adicionar registro…") { entryEditor = .new(task) }
                Button("Renomear…") { ask(.renameTask(task)) }
                if let project = task.project, !(project.folders ?? []).isEmpty {
                    Menu("Mover para") {
                        ForEach(project.folderList) { folder in
                            Button(folder.name) { task.folder = folder; store.save() }
                                .disabled(task.folder == folder)
                        }
                        Divider()
                        Button("Fora das pastas") { task.folder = nil; store.save() }
                            .disabled(task.folder == nil)
                    }
                }
                Divider()
                Button("Apagar tarefa…", role: .destructive) {
                    if (task.entries ?? []).isEmpty { remove(.item(.task(task))) } else { deleting = .item(.task(task)) }
                }
            }
    }

    private func visible(_ tasks: [TaskItem]) -> [TaskItem] {
        recentOnly ? tasks.filter { isRecent([$0]) } : tasks
    }

    private func isRecent(_ tasks: [TaskItem]) -> Bool {
        tasks.contains { ($0.lastStart ?? .distantPast) >= recentStart || $0.isRunning }
    }

    private func expansion(_ id: PersistentIdentifier, in set: Binding<Set<PersistentIdentifier>>, inverted: Bool = false) -> Binding<Bool> {
        Binding(
            get: { set.wrappedValue.contains(id) != inverted },
            set: { open in
                if open != inverted { set.wrappedValue.insert(id) } else { set.wrappedValue.remove(id) }
            }
        )
    }

    // MARK: Entries

    private var shownEntries: [TimeEntry] {
        switch selection {
        case let .project(project): entries.filter { $0.task?.project == project }
        case let .folder(folder): entries.filter { $0.task?.folder == folder }
        case let .task(task): entries.filter { $0.task == task }
        case nil: entries.filter { $0.start >= recentStart || $0.end == nil }
        }
    }

    private var entriesPane: some View {
        let shown = shownEntries
        return ScrollView {
            EntriesList(
                entries: shown,
                now: store.now,
                onEdit: { entryEditor = .edit($0) },
                onDelete: { entry in
                    if entry.duration(at: store.now) > 0 { deleting = .entry(entry) } else { remove(.entry(entry)) }
                }
            )
            .padding(.bottom, Theme.Space.xl)
        }
        .background(.background)
        .overlay {
            if shown.isEmpty {
                switch selection {
                case let .task(task):
                    EmptyState(title: "Essa tarefa ainda não tem tempo", systemImage: "clock", message: "Dê play nela ou adicione um registro à mão.") {
                        Button("Adicionar registro") { entryEditor = .new(task) }
                            .buttonStyle(.glass)
                    }
                case nil:
                    EmptyState(title: "Nada nos últimos 30 dias", systemImage: "clock", message: "Escolha uma pasta ou tarefa à esquerda pra ver registros mais antigos.") {}
                default:
                    EmptyState(title: "Nada registrado aqui ainda", systemImage: "clock", message: "O tempo das tarefas aparece aqui por dia.") {}
                }
            }
        }
    }

    private var subtitle: String {
        switch selection {
        case let .project(project): project.name
        case let .folder(folder): folder.name
        case let .task(task): [task.folder?.name, task.name].compactMap(\.self).joined(separator: " › ")
        case nil: "últimos 30 dias"
        }
    }

    private var selectedProject: Project? {
        switch selection {
        case let .project(project): project
        case let .folder(folder): folder.project
        case let .task(task): task.project
        case nil: nil
        }
    }

    private var selectedFolder: TaskFolder? {
        switch selection {
        case let .folder(folder): folder
        case let .task(task): task.folder
        default: nil
        }
    }

    private var selectedTask: TaskItem? {
        if case let .task(task) = selection { task } else { nil }
    }

    // MARK: Naming and deleting

    enum Naming {
        case newTask(Project, TaskFolder?)
        case renameTask(TaskItem)

        var title: String {
            switch self {
            case let .newTask(project, folder): "Nova tarefa em \(folder?.name ?? project.name)"
            case .renameTask: "Renomear tarefa"
            }
        }

        var isRename: Bool {
            switch self {
            case .renameTask: true
            default: false
            }
        }
    }

    enum TreeItemOrEntry {
        case item(TreeItem)
        case entry(TimeEntry)

        func question(at now: Date) -> String {
            switch self {
            case let .item(.project(project)): "Apagar \(project.name) com todas as pastas, tarefas e \(project.total(at: now).hm) registradas?"
            case let .item(.folder(folder)): "Apagar a pasta \(folder.name) com as tarefas e \(folder.total(at: now).hm) registradas?"
            case let .item(.task(task)): "Apagar \(task.name) e \(task.total(at: now).hm) registradas?"
            case let .entry(entry): "Apagar o registro de \(entry.duration(at: now).hm) em \(entry.task?.name ?? "")?"
            }
        }
    }

    private func ask(_ request: Naming) {
        switch request {
        case let .renameTask(task): newName = task.name
        default: newName = ""
        }
        naming = request
    }

    /// Creates "Nova pasta" at the top of the project and opens its editor with the name selected.
    private func newFolder(in project: Project) {
        let folder = store.makeFolder("Nova pasta", in: project)
        store.save()
        recentOnly = false
        collapsedProjects.remove(project.persistentModelID)
        selection = .folder(folder)
        // The row is only in the window after this update, and the popover needs it there.
        Task {
            try? await Task.sleep(for: .milliseconds(150))
            editingFolder = folder
        }
    }

    private func saveName() {
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let naming else { return }
        switch naming {
        case let .newTask(project, folder):
            selection = .task(store.makeTask(name, in: project, folder: folder))
        case let .renameTask(task): task.name = name
        }
        store.save()
    }

    private func remove(_ target: TreeItemOrEntry) {
        switch target {
        case let .item(.project(project)): context.delete(project)
        case let .item(.folder(folder)): context.delete(folder)
        case let .item(.task(task)): context.delete(task)
        case let .entry(entry): context.delete(entry)
        }
        if case .item = target { selection = nil }
        store.save()
    }
}

/// A project or folder in the tree: icon in the project's colour, name, total.
struct TreeRow: View {
    let systemImage: String
    let color: Color
    let name: String
    let total: TimeInterval
    var isProject = false

    var body: some View {
        HStack(spacing: Theme.Space.s) {
            Image(systemName: systemImage)
                .foregroundStyle(color)
                .font(.zoomed(isProject ? .title3 : .body))
            Text(name)
                .font(isProject ? .zoomed(.body).weight(.semibold) : .zoomed(.body))
                .lineLimit(1)
                .help(name)
            Spacer(minLength: Theme.Space.s)
            Text(total.hm)
                .font(.zoomed(.subheadline).monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, Theme.Space.xs)
    }
}

/// A task in the tree. Play shows on hover and always on the running task.
struct TaskTreeRow: View {
    let task: TaskItem
    let now: Date
    /// Lets the gallery draw the hover without a mouse.
    var previewHover = false

    @Environment(TimerStore.self) private var store
    @State private var hovering = false

    var body: some View {
        let isRunning = task.isRunning
        HStack(spacing: Theme.Space.s) {
            PlayCircle(isRunning: isRunning, size: 18) { store.toggle(task) }
                .opacity(hovering || previewHover || isRunning ? 1 : 0)
                .accessibilityLabel(isRunning ? "Parar \(task.name)" : "Iniciar \(task.name)")
            Text(task.name)
                .lineLimit(1)
                .help(task.name)
            Spacer(minLength: Theme.Space.s)
            Text(isRunning ? task.total(at: now).clock : task.total(at: now).hm)
                .font(.zoomed(.subheadline).monospacedDigit())
                .foregroundStyle(isRunning ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
        }
        .padding(.vertical, Theme.Space.xs)
        .onHover { hovering = $0 }
    }
}

/// Sheet to fix or add an entry by hand. A running entry only edits its start.
struct EntryEditor: View {
    enum Target: Identifiable {
        case edit(TimeEntry)
        case new(TaskItem)

        var id: String {
            switch self {
            case let .edit(entry): "edit-\(entry.persistentModelID.hashValue)"
            case let .new(task): "new-\(task.persistentModelID.hashValue)"
            }
        }
    }

    let target: Target
    @Environment(TimerStore.self) private var store
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @State private var start: Date
    @State private var end: Date

    init(target: Target, start: Date? = nil, end: Date? = nil) {
        self.target = target
        switch target {
        case let .edit(entry):
            _start = State(initialValue: start ?? entry.start)
            _end = State(initialValue: end ?? entry.end ?? .now)
        case .new:
            _start = State(initialValue: start ?? Date.now.addingTimeInterval(-3600))
            _end = State(initialValue: end ?? .now)
        }
    }

    var body: some View {
        let entry: TimeEntry? = if case let .edit(entry) = target { entry } else { nil }
        let task: TaskItem? = switch target {
        case let .edit(entry): entry.task
        case let .new(task): task
        }
        let isRunning = entry != nil && entry?.end == nil
        let invalid = !isRunning && end <= start

        VStack(alignment: .leading, spacing: Theme.Space.l) {
            VStack(alignment: .leading, spacing: 2) {
                Text(entry == nil ? "Adicionar registro" : "Editar registro").font(.zoomed(.title2))
                Text(task?.name ?? "").foregroundStyle(.secondary).lineLimit(2)
            }
            Form {
                DatePicker("Início", selection: $start)
                if isRunning {
                    LabeledContent("Fim", value: "Contando agora")
                } else {
                    DatePicker("Fim", selection: $end)
                }
                LabeledContent("Duração", value: invalid ? "—" : (isRunning ? max(0, store.now.timeIntervalSince(start)) : end.timeIntervalSince(start)).short)
            }
            .formStyle(.grouped)
            if invalid {
                Label("O fim tem que ser depois do início", systemImage: "exclamationmark.circle.fill")
                    .foregroundStyle(.red)
                    .font(.zoomed(.subheadline))
            }
            HStack {
                if let entry {
                    Button("Apagar registro", role: .destructive) {
                        context.delete(entry)
                        store.save()
                        dismiss()
                    }
                    .buttonStyle(.glass)
                    .foregroundStyle(.red)
                }
                Spacer()
                Button("Cancelar", role: .cancel) { dismiss() }
                    .buttonStyle(.glass)
                    .keyboardShortcut(.cancelAction)
                Button("Salvar") { save(entry: entry, task: task, isRunning: isRunning) }
                    .buttonStyle(.glassProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(invalid)
            }
        }
        .padding(Theme.Space.xl)
        .frame(width: Zoom.size(420))
    }

    private func save(entry: TimeEntry?, task: TaskItem?, isRunning: Bool) {
        if let entry {
            entry.start = start
            if !isRunning { entry.end = end }
        } else if let task {
            context.insert(TimeEntry(start: start, end: end, source: .manual, task: task))
        }
        store.save()
        dismiss()
    }
}

func chooseFolder() -> String? {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.allowsMultipleSelection = false
    panel.prompt = "Ligar pasta"
    return panel.runModal() == .OK ? panel.url?.path : nil
}

import SwiftData
import SwiftUI

enum Screen: Hashable {
    case tracking, timeline, reports
}

/// Main window: Tracking, Timeline and Reports in the sidebar, with the player at its bottom.
struct MainView: View {
    @State private var screen: Screen?
    @State private var columns = NavigationSplitViewVisibility.all
    /// The snapshot boards put a screen in a given state here; the app leaves it nil.
    private let boardDetail: AnyView?

    init(initialScreen: Screen = .tracking, boardDetail: AnyView? = nil) {
        _screen = State(initialValue: initialScreen)
        self.boardDetail = boardDetail
    }

    var body: some View {
        NavigationSplitView(columnVisibility: $columns) {
            List(selection: $screen) {
                Label("Tracking", systemImage: "play.square.stack").tag(Screen.tracking).font(.zoomed(.body))
                Label("Timeline", systemImage: "calendar.day.timeline.left").tag(Screen.timeline).font(.zoomed(.body))
                Label("Reports", systemImage: "chart.bar.xaxis").tag(Screen.reports).font(.zoomed(.body))
            }
            .toolbar(removing: .sidebarToggle)
            .safeAreaInset(edge: .bottom) { MiniPlayer() }
            .zoomedControls()
            .navigationSplitViewColumnWidth(min: Zoom.size(170), ideal: Zoom.size(190), max: Zoom.size(240))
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
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button("Sidebar", systemImage: "sidebar.left") {
                    withAnimation { columns = columns == .detailOnly ? .all : .detailOnly }
                }
                .toolbarCircle()
                .help(columns == .detailOnly ? "Show Sidebar" : "Hide Sidebar")
            }
            .sharedBackgroundVisibility(.hidden)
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

/// Tracking: projects › folders › tasks on the left, the entries of what's selected (or of the last 30 days) on the right.
struct TrackingView: View {
    @Environment(TimerStore.self) private var store
    @Environment(\.modelContext) private var context
    @Query(sort: \Project.name) private var projects: [Project]
    @Query(sort: \TimeEntry.start, order: .reverse) private var entries: [TimeEntry]
    @State private var selection: TreeItem?
    @State private var withTimeOnly: Bool
    /// Any day of the month on screen.
    @State private var month: Date

    init(initialSelection: TreeItem? = nil, month: Date = .now, withTimeOnly: Bool = false) {
        _selection = State(initialValue: initialSelection)
        _month = State(initialValue: month)
        _withTimeOnly = State(initialValue: withTimeOnly)
    }

    @State private var collapsedProjects: Set<PersistentIdentifier> = []
    @State private var expandedFolders: Set<PersistentIdentifier> = []
    @State private var projectEditor: ProjectEditor.Target?
    @State private var entryEditor: EntryEditor.Target?
    @State private var naming: Naming?
    @State private var editingFolder: TaskFolder?
    @State private var newName = ""
    @State private var deleting: TreeItemOrEntry?

    private var monthInterval: DateInterval { ReportScale.month.interval(anchor: month, custom: month...month) }
    private var isCurrentMonth: Bool { monthInterval.start <= store.now && store.now < monthInterval.end }
    /// "December", for sentences.
    private var monthName: String { month.formatted(.dateTime.month(.wide).locale(appLocale)) }

    /// Same rule as reports: an entry counts whole in the month where it started.
    private var monthEntries: [TimeEntry] {
        let interval = monthInterval
        return entries.filter { interval.start <= $0.start && $0.start < interval.end }
    }

    /// Seconds per task in the month on screen.
    private var monthTotals: [PersistentIdentifier: TimeInterval] {
        let now = store.now
        return monthEntries.reduce(into: [:]) { totals, entry in
            guard let id = entry.task?.persistentModelID else { return }
            totals[id, default: 0] += entry.duration(at: now)
        }
    }

    var body: some View {
        Group {
            if projects.isEmpty {
                EmptyState(
                    title: "No projects yet",
                    systemImage: "folder",
                    message: "Create a project for each client and link the folder where you work with Claude."
                ) {
                    Button("New Project") { projectEditor = .new }
                        .buttonStyle(.glassProminent)
                }
            } else {
                VStack(spacing: 0) {
                    PeriodHeader(
                        title: ReportScale.month.title(monthInterval),
                        onPrevious: { moveMonth(-1) },
                        onToday: { month = store.now },
                        onNext: { moveMonth(1) }
                    ) {
                        PeriodTotal(amount: shownEntries.amount(at: store.now), seconds: shownEntries.reduce(0) { $0 + $1.duration(at: store.now) })
                    }
                    Divider()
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
        }
        .navigationTitle("Entries")
        .navigationSubtitle(subtitle)
        .zoomedControls()
        .toolbar {
            ToolbarItem(placement: .navigation) {
                ToolbarSegments(options: [(String(localized: "All"), false), (String(localized: "With Time"), true)], selection: $withTimeOnly)
                    .help("With Time: only the tasks with entries in the month")
            }
            .sharedBackgroundVisibility(.hidden)
            ToolbarItem(placement: .navigation) {
                Menu {
                    Button("New Project…") { projectEditor = .new }
                    Button("New Folder…") { newFolder(in: selectedProject ?? projects[0]) }
                        .disabled(projects.isEmpty)
                    Button("New Task…") { ask(.newTask(selectedProject ?? projects[0], selectedFolder)) }
                        .disabled(projects.isEmpty)
                } label: {
                    Label("New", systemImage: "plus")
                        .foregroundStyle(.tint)
                        .toolbarMenuCircle()
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .help("New project, folder or task")
            }
            .sharedBackgroundVisibility(.hidden)
            ToolbarItem(placement: .primaryAction) {
                Button {
                    if case let .task(task) = selection { entryEditor = .new(task) }
                } label: {
                    Label("Add Entry", systemImage: "plus.circle")
                        .foregroundStyle(.tint)
                }
                .toolbarCircle()
                .disabled(selectedTask == nil)
                .help(selectedTask == nil ? "Choose a task to add an entry" : "Add Entry")
            }
            .sharedBackgroundVisibility(.hidden)
        }
        .sheet(item: $projectEditor) { ProjectEditor(target: $0) }
        .sheet(item: $entryEditor) { EntryEditor(target: $0) }
        .alert(naming?.title ?? "", isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } })) {
            TextField("Name", text: $newName)
            Button(naming?.isRename == true ? "Save" : "Create") { saveName() }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog(
            deleting?.question(at: store.now) ?? "",
            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })
        ) {
            Button("Delete", role: .destructive) {
                if let deleting { remove(deleting) }
            }
        }
    }

    // MARK: Tree

    private var tree: some View {
        let totals = monthTotals
        func total(_ tasks: [TaskItem]?) -> TimeInterval { (tasks ?? []).reduce(0) { $0 + (totals[$1.persistentModelID] ?? 0) } }
        let shownProjects = projects.filter { !withTimeOnly || hasTime($0.tasks ?? [], totals) }
        return List(selection: $selection) {
            ForEach(shownProjects) { project in
                DisclosureGroup(isExpanded: expansion(project.persistentModelID, in: $collapsedProjects, inverted: true)) {
                    ForEach(project.folderList.filter { !withTimeOnly || hasTime($0.tasks ?? [], totals) }) { folder in
                        DisclosureGroup(isExpanded: expansion(folder.persistentModelID, in: $expandedFolders)) {
                            ForEach(visible(folder.taskList, totals)) { taskRow($0, totals) }
                        } label: {
                            TreeRow(systemImage: "folder.fill", color: Theme.projectColor(folder.shownColorName), name: folder.name, total: total(folder.tasks))
                                .tag(TreeItem.folder(folder))
                                .listRowSeparator(.hidden)
                                .popover(isPresented: Binding(get: { editingFolder == folder }, set: { if !$0 { editingFolder = nil } }), arrowEdge: .trailing) {
                                    FolderEditor(folder: folder)
                                }
                                .contextMenu {
                                    Button("Edit Folder…") { editingFolder = folder }
                                    Button("New Task…") { ask(.newTask(project, folder)) }
                                    Divider()
                                    Button("Delete Folder…", role: .destructive) { deleting = .item(.folder(folder)) }
                                }
                        }
                    }
                    ForEach(visible(project.looseTasks, totals)) { taskRow($0, totals) }
                } label: {
                    TreeRow(systemImage: "folder.fill", color: Theme.projectColor(project.colorName), name: project.name, total: total(project.tasks), isProject: true)
                        .tag(TreeItem.project(project))
                        .listRowSeparator(.hidden)
                        .contextMenu {
                            Button("Edit Project…") { projectEditor = .edit(project) }
                            Button("New Folder…") { newFolder(in: project) }
                            Button("New Task…") { ask(.newTask(project, nil)) }
                            Divider()
                            Button("Delete Project…", role: .destructive) { deleting = .item(.project(project)) }
                        }
                }
            }
        }
        // The window's list keeps a fixed row height and ignores the rows' own padding.
        .environment(\.defaultMinListRowHeight, Zoom.size(32))
        .overlay {
            if shownProjects.isEmpty {
                EmptyState(title: "No tasks with time in \(monthName)", systemImage: "calendar", message: "Choose “All” to see the tasks without entries in the month.") {}
            }
        }
    }

    private func taskRow(_ task: TaskItem, _ totals: [PersistentIdentifier: TimeInterval]) -> some View {
        TaskTreeRow(task: task, now: store.now, total: totals[task.persistentModelID] ?? 0)
            .tag(TreeItem.task(task))
            .listRowSeparator(.hidden)
            .contextMenu {
                Button(task.isRunning ? "Stop" : "Start") { store.toggle(task) }
                Button("Add Entry…") { entryEditor = .new(task) }
                Button("Rename…") { ask(.renameTask(task)) }
                if let project = task.project, !(project.folders ?? []).isEmpty {
                    Menu("Move To") {
                        ForEach(project.folderList) { folder in
                            Button(folder.name) { task.folder = folder; store.save() }
                                .disabled(task.folder == folder)
                        }
                        Divider()
                        Button("Outside Folders") { task.folder = nil; store.save() }
                            .disabled(task.folder == nil)
                    }
                }
                Divider()
                Button("Delete Task…", role: .destructive) {
                    if (task.entries ?? []).isEmpty { remove(.item(.task(task))) } else { deleting = .item(.task(task)) }
                }
            }
    }

    private func visible(_ tasks: [TaskItem], _ totals: [PersistentIdentifier: TimeInterval]) -> [TaskItem] {
        withTimeOnly ? tasks.filter { hasTime([$0], totals) } : tasks
    }

    private func hasTime(_ tasks: [TaskItem], _ totals: [PersistentIdentifier: TimeInterval]) -> Bool {
        tasks.contains { totals[$0.persistentModelID] != nil || ($0.isRunning && isCurrentMonth) }
    }

    private func moveMonth(_ step: Int) {
        month = Calendar.current.date(byAdding: .month, value: step, to: monthInterval.start)!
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
        let entries = monthEntries
        return switch selection {
        case let .project(project): entries.filter { $0.task?.project == project }
        case let .folder(folder): entries.filter { $0.task?.folder == folder }
        case let .task(task): entries.filter { $0.task == task }
        case nil: entries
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
                    EmptyState(title: "This task has no time in \(monthName)", systemImage: "clock", message: "Play it or add an entry by hand.") {
                        Button("Add Entry") { entryEditor = .new(task) }
                            .buttonStyle(.glass)
                    }
                default:
                    EmptyState(title: "Nothing recorded in \(monthName)", systemImage: "clock", message: "Use ‹ and › to see other months.") {
                        if !isCurrentMonth {
                            Button("Go to This Month") { month = store.now }
                                .buttonStyle(.glass)
                        }
                    }
                }
            }
        }
    }

    private var subtitle: String {
        switch selection {
        case let .project(project): project.name
        case let .folder(folder): folder.name
        case let .task(task): [task.folder?.name, task.name].compactMap(\.self).joined(separator: " › ")
        case nil: String(localized: "all projects")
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
            case let .newTask(project, folder): String(localized: "New task in \(folder?.name ?? project.name)")
            case .renameTask: String(localized: "Rename task")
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
            case let .item(.project(project)): String(localized: "Delete \(project.name) with all its folders, tasks and \(project.total(at: now).hm) recorded?")
            case let .item(.folder(folder)): String(localized: "Delete the folder \(folder.name) with its tasks and \(folder.total(at: now).hm) recorded?")
            case let .item(.task(task)): String(localized: "Delete \(task.name) and \(task.total(at: now).hm) recorded?")
            case let .entry(entry): String(localized: "Delete the \(entry.duration(at: now).hm) entry in \(entry.task?.name ?? "")?")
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

    /// Creates "New folder" at the top of the project and opens its editor with the name selected.
    private func newFolder(in project: Project) {
        let folder = store.makeFolder(String(localized: "New folder"), in: project)
        store.save()
        withTimeOnly = false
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
    /// The total to show; the task's whole time when nil.
    var total: TimeInterval?
    /// Lets the gallery draw the hover without a mouse.
    var previewHover = false

    @Environment(TimerStore.self) private var store
    @State private var hovering = false

    var body: some View {
        let isRunning = task.isRunning
        HStack(spacing: Theme.Space.s) {
            PlayCircle(isRunning: isRunning, size: 18) { store.toggle(task) }
                .opacity(hovering || previewHover || isRunning ? 1 : 0)
                .accessibilityLabel(isRunning ? "Stop \(task.name)" : "Start \(task.name)")
            Text(task.name)
                .font(.zoomed(.body))
                .lineLimit(1)
                .help(task.name)
            Spacer(minLength: Theme.Space.s)
            let shown = total ?? task.total(at: now)
            Text(isRunning ? shown.clock : shown.hm)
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
                Text(entry == nil ? "Add Entry" : "Edit Entry").font(.zoomed(.title2))
                Text(task?.name ?? "").foregroundStyle(.secondary).lineLimit(2)
            }
            Form {
                DatePicker("Start time", selection: $start)
                if isRunning {
                    LabeledContent("End time", value: String(localized: "Counting now"))
                } else {
                    DatePicker("End time", selection: $end)
                }
                LabeledContent("Duration", value: invalid ? "—" : (isRunning ? max(0, store.now.timeIntervalSince(start)) : end.timeIntervalSince(start)).short)
            }
            .formStyle(.grouped)
            if invalid {
                Label("The end has to be after the start", systemImage: "exclamationmark.circle.fill")
                    .foregroundStyle(.red)
                    .font(.zoomed(.subheadline))
            }
            HStack {
                if let entry {
                    Button("Delete Entry", role: .destructive) {
                        context.delete(entry)
                        store.save()
                        dismiss()
                    }
                    .buttonStyle(.glass)
                    .foregroundStyle(.red)
                }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .buttonStyle(.glass)
                    .keyboardShortcut(.cancelAction)
                Button("Save") { save(entry: entry, task: task, isRunning: isRunning) }
                    .buttonStyle(.glassProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(invalid)
            }
        }
        .padding(Theme.Space.xl)
        .frame(width: Zoom.size(420))
        .zoomedControls()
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
    panel.prompt = String(localized: "Link Folder")
    return panel.runModal() == .OK ? panel.url?.path : nil
}

import Foundation
import SwiftData
import Testing

@MainActor
struct TimerStoreTests {
    let store: TimerStore
    let pinecrest: Project
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    init() throws {
        let config = ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        let container = try ModelContainer(for: timeCounterSchema, configurations: config)
        store = TimerStore(container: container)
        store.idleMinutes = 10
        pinecrest = Project(name: "Pinecrest", hourlyRate: 120, folderPath: "/tmp/tc-tests/pinecrest")
        store.context.insert(pinecrest)
        store.context.insert(Project(name: "Pinecrest Admin", folderPath: "/tmp/tc-tests/pinecrest/admin"))
    }

    @Test func durationFormats() {
        #expect(TimeInterval(59).short == "0min")
        #expect(TimeInterval(45 * 60).short == "45min")
        #expect(TimeInterval(85 * 60 + 30).short == "1h 25min")
        #expect(TimeInterval(12 * 3600).short == "12h")
        #expect(TimeInterval(85 * 60 + 7).clock == "1:25:07")
        #expect(Decimal(1250).brl == "R$\u{a0}1.250,00")
    }

    @Test func folderRateOverridesProjectAndNonBillableEarnsNothing() {
        let november = TaskFolder(name: "Novembro", project: pinecrest)
        let task = TaskItem(name: "Dev", project: pinecrest, folder: november)
        let entry = TimeEntry(start: t0, end: t0 + 1800, source: .manual, task: task)
        store.context.insert(november)
        store.context.insert(task)
        store.context.insert(entry)
        #expect(entry.amount(at: t0) == 60)
        november.hourlyRate = 100
        #expect(entry.amount(at: t0) == 50)
        november.isBillable = false
        #expect([entry].amount(at: t0) == nil)

        let other = Project(name: "Outro")
        store.context.insert(other)
        november.move(to: other)
        #expect(task.project == other)
    }

    @Test func folderMatchingPicksDeepestAndRespectsBoundaries() {
        #expect(store.project(forFolder: "/tmp/tc-tests/pinecrest")?.name == "Pinecrest")
        #expect(store.project(forFolder: "/tmp/tc-tests/pinecrest/src/app")?.name == "Pinecrest")
        #expect(store.project(forFolder: "/tmp/tc-tests/pinecrest/admin/web")?.name == "Pinecrest Admin")
        #expect(store.project(forFolder: "/tmp/tc-tests/pinecrest-old") == nil)
    }

    @Test func onlyOneTimerRunsAndNamedTasksAreReused() {
        let first = store.start(task: "PIN-214", in: pinecrest, source: .manual, at: t0)
        let second = store.start(task: "pin-214", in: pinecrest, source: .claude, at: t0 + 60)
        #expect(first.end == t0 + 60)
        #expect(second.task === first.task)
        #expect(store.running === second)
    }

    @Test func heartbeatStartsContinuesAndKeepsManualTimersOfOtherProjects() {
        store.start(task: "Reunião", in: Project(name: "Outro"), source: .manual, at: t0)
        store.heartbeat(cwd: "/tmp/tc-tests/pinecrest/src", at: t0 + 60)
        #expect(store.running?.task?.name == "Reunião")

        store.stop(at: t0 + 120)
        store.heartbeat(cwd: "/tmp/tc-tests/pinecrest/src", at: t0 + 180)
        #expect(store.running?.task?.project === pinecrest)
        #expect(store.running?.task?.name == "Geral")
        #expect(store.running?.source == .claude)

        store.heartbeat(cwd: "/tmp/tc-tests/pinecrest", at: t0 + 240)
        #expect(store.running?.lastActivity == t0 + 240)
    }

    @Test func idleClaudeTimerEndsAtLastActivity() {
        let entry = store.start(task: "PIN-214", in: pinecrest, source: .claude, at: t0)
        store.heartbeat(cwd: "/tmp/tc-tests/pinecrest", at: t0 + 300)
        store.pauseIfIdle(at: t0 + 300 + 9 * 60)
        #expect(entry.end == nil)
        store.pauseIfIdle(at: t0 + 300 + 11 * 60)
        #expect(entry.end == t0 + 300)
        #expect(store.running == nil)
        #expect(store.autoPaused?.at == t0 + 300)
        store.start(task: "PIN-214", in: pinecrest, source: .manual, at: t0 + 3600)
        #expect(store.autoPaused == nil)
    }

    @Test func idleManualTimerKeepsRunning() {
        let entry = store.start(task: "PIN-214", in: pinecrest, source: .manual, at: t0)
        store.pauseIfIdle(at: t0 + 3600)
        #expect(entry.end == nil)
    }

    @Test func socketRoundTrip() async throws {
        let path = "/tmp/tc-test-\(UUID().uuidString.prefix(8)).sock"
        store.startServer(path: path)
        defer { unlink(path) }
        let request = Request(command: .start, task: "Via socket", cwd: "/tmp/tc-tests/pinecrest", source: "claude")
        // The server answers on the main queue, so the client must not block it.
        let response = try await Task.detached { try IPC.send(request, path: path) }.value
        #expect(response.ok)
        #expect(response.running?.task == "Via socket")
        #expect(response.running?.source == "claude")
    }
}

@MainActor
struct ReportTests {
    @Test func groupsByProjectCountsRunningAndExportsCSV() throws {
        let config = ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        let container = try ModelContainer(for: timeCounterSchema, configurations: config)
        let context = container.mainContext
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let pinecrest = Project(name: "Pinecrest", hourlyRate: 120)
        let free = Project(name: "Sem; valor")
        context.insert(pinecrest)
        context.insert(free)
        let metas = TaskItem(name: "Tela \"metas\"", project: pinecrest)
        let other = TaskItem(name: "Landing", project: free)
        context.insert(metas)
        context.insert(other)
        context.insert(TimeEntry(start: t0, end: t0 + 5400, source: .manual, task: metas))
        context.insert(TimeEntry(start: t0 + 7200, source: .claude, task: metas))
        context.insert(TimeEntry(start: t0, end: t0 + 1800, source: .manual, task: other))
        context.insert(TimeEntry(start: t0 - 86400 * 30, end: t0 - 86400 * 30 + 3600, source: .manual, task: other))
        let entries = try context.fetch(FetchDescriptor<TimeEntry>())

        let report = Report(entries: entries, interval: DateInterval(start: t0 - 3600, duration: 86400), now: t0 + 9000)
        #expect(report.projects.map(\.name) == ["Pinecrest", "Sem; valor"])
        #expect(report.projects[0].seconds == 5400 + 1800)
        #expect(report.projects[0].amount == 240)
        #expect(report.projects[1].amount == nil)
        #expect(report.amount == 240)
        #expect(report.running != nil)

        let lines = report.csv(now: t0 + 9000).split(separator: "\n")
        #expect(lines.count == 4)
        #expect(lines[0] == "Data;Início;Fim;Projeto;Tarefa;Horas;Valor (R$)")
        #expect(lines.contains { $0.hasSuffix(";Pinecrest;\"Tela \"\"metas\"\"\";1,50;180,00") })
        #expect(lines.contains { $0.contains(";\"Sem; valor\";Landing;0,50;") })
    }
}

@MainActor
struct ImportTests {
    @Test func csvFieldsNeverStartAFormula() {
        #expect(Report.csvField("=HYPERLINK(\"x\")") == "\"'=HYPERLINK(\"\"x\"\")\"")
        #expect(Report.csvField("@SUM(A1)") == "'@SUM(A1)")
        #expect(Report.csvField("PIN-214 Tela de metas") == "PIN-214 Tela de metas")
        #expect(Report.csvField("1,50") == "1,50")
        #expect(Report.csvField("\r\n=1+1") == "\"'\r\n=1+1\"")
        #expect(Report.csvField("a\r\nb") == "\"a\r\nb\"")
        #expect(Report.csvField("a\"\u{301};b") == "\"a\"\"\u{301};b\"")
    }

    @Test func importMergesByNameSetsRateOnNewProjectsAndSkipsWhatExists() throws {
        let config = ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        let store = TimerStore(container: try ModelContainer(for: timeCounterSchema, configurations: config))
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let entries = [
            ImportedEntry(project: "Pinecrest", task: "Reunião semanal", start: t0, end: t0 + 3600, hourlyRate: 80),
            ImportedEntry(project: "pinecrest", task: "Reunião Semanal", start: t0 + 86_400, end: t0 + 90_000, hourlyRate: 80),
            ImportedEntry(project: "Pinecrest", task: "Desenvolvimento do app", start: t0 + 4000, end: t0 + 7600, hourlyRate: 80),
            ImportedEntry(project: "Pinecrest", task: "Vazio", start: t0, end: t0, hourlyRate: 80),
        ]

        #expect(store.importEntries(entries).message == "Importei 3 registros")
        #expect(store.projects.count == 1)
        let pinecrest = try #require(store.project(named: "Pinecrest"))
        #expect(pinecrest.hourlyRate == 80)
        #expect(pinecrest.taskList.map(\.name).sorted() == ["Desenvolvimento do app", "Reunião semanal"])
        #expect(pinecrest.total(at: t0) == 3 * 3600)

        let again = store.importEntries(entries + [ImportedEntry(project: "Pinecrest", task: "Reunião semanal", start: t0 + 172_800, end: t0 + 176_400)])
        #expect(again.message == "Importei 1 registro, 3 já estavam no TimeCounter")
        #expect(pinecrest.total(at: t0) == 4 * 3600)
    }

    @Test func foldersKeepSameNamedTasksApartAndNewTasksGoInTheCurrentFolder() throws {
        let config = ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        let store = TimerStore(container: try ModelContainer(for: timeCounterSchema, configurations: config))
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        _ = store.importEntries([
            ImportedEntry(project: "Pinecrest", task: "Reunião semanal", folder: "Outubro de 2026", start: t0, end: t0 + 3600, hourlyRate: 80),
            ImportedEntry(project: "Pinecrest", task: "Reunião semanal", folder: "Novembro de 2026", start: t0 + 86_400, end: t0 + 90_000),
            ImportedEntry(project: "Pinecrest", task: "Reunião semanal", folder: "novembro de 2026", start: t0 + 172_800, end: t0 + 176_400),
        ])
        let pinecrest = try #require(store.project(named: "Pinecrest"))
        #expect(pinecrest.folderList.map(\.name) == ["Novembro de 2026", "Outubro de 2026"])
        #expect(pinecrest.taskList.count == 2)

        let created = store.start(task: "Code review", in: pinecrest, source: .claude, at: t0 + 200_000)
        #expect(created.task?.folder?.name == "Novembro de 2026")
        let reused = store.start(task: "reunião semanal", in: pinecrest, source: .manual, at: t0 + 300_000)
        #expect(reused.task?.folder?.name == "Novembro de 2026")
        #expect(pinecrest.taskList.count == 3)
    }
}

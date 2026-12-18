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
        #expect(Decimal(1250).money == "R$\u{a0}1.250,00")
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

    @Test func oneTimerPerSessionAndNamedTasksAreReused() {
        let first = store.start(task: "PIN-214", in: pinecrest, source: .manual, at: t0)
        let second = store.start(task: "pin-214", in: pinecrest, source: .claude, at: t0 + 60)
        #expect(first.end == t0 + 60)
        #expect(second.task === first.task)
        #expect(store.running === second)

        let parallel = store.start(task: "PIN-300", in: pinecrest, source: .claude, at: t0 + 120, session: "a")
        #expect(second.end == nil)
        #expect(store.runningEntries.map(\.task?.name) == [parallel.task?.name, "PIN-214"])
    }

    @Test func sessionsCountBesideEachOtherAndBesideTheUsersTimer() throws {
        let meeting = store.start(task: "Reunião", in: Project(name: "Outro"), source: .manual, at: t0)
        store.heartbeat(cwd: "/tmp/tc-tests/pinecrest/src", session: "a", at: t0 + 60)
        let a = try #require(store.running(for: "a"))
        #expect(a.task?.project === pinecrest)
        #expect(a.task?.name == "General")
        #expect(a.source == .claude)
        #expect(meeting.end == nil)

        let b1 = store.start(task: "PIN-300", in: pinecrest, source: .claude, at: t0 + 120, session: "b")
        store.start(task: "PIN-301", in: pinecrest, source: .claude, at: t0 + 180, session: "b")
        #expect(b1.end == t0 + 180)
        #expect(store.runningEntries.count == 3)

        store.heartbeat(cwd: "/tmp/tc-tests/pinecrest", session: "a", at: t0 + 240)
        #expect(a.lastActivity == t0 + 240)
        let status = store.status(for: "a").message.split(separator: "\n")
        #expect(status.first?.hasPrefix("Counting General (Pinecrest)") == true)
        #expect(status.contains { $0.hasPrefix("Also counting Reunião (Outro)") && $0.hasSuffix("started by the user") })

        store.pauseIfIdle(at: t0 + 180 + 11 * 60)
        #expect(store.running(for: "b") == nil)
        #expect(a.end == nil)
        #expect(meeting.end == nil)
    }

    @Test func hooksJoinTheUsersTimerOnTheSameProjectAndResumeTheirOwnTask() {
        let manual = store.start(task: "PIN-214", in: pinecrest, source: .manual, at: t0)
        store.heartbeat(cwd: "/tmp/tc-tests/pinecrest", session: "a", at: t0 + 60)
        #expect(store.runningEntries.count == 1)
        store.stop(manual, at: t0 + 120)

        let own = store.start(task: "PIN-300", in: pinecrest, source: .claude, at: t0 + 180, session: "a")
        store.start(task: "PIN-400", in: pinecrest, source: .claude, at: t0 + 200, session: "b")
        store.stop(own, at: t0 + 240)
        store.heartbeat(cwd: "/tmp/tc-tests/unlinked", session: "a", at: t0 + 300)
        #expect(store.running(for: "a")?.task === own.task)
        #expect(store.runningEntries.count == 2)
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

    @Test func stopOnlyEndsTheCallersOwnTimer() {
        let start = Request(command: .start, task: "PIN-214", cwd: "/tmp/tc-tests/pinecrest", source: "claude", session: "a")
        #expect(store.handle(start).ok)
        #expect(store.handle(Request(command: .stop, session: "b")).message.contains("another timer keeps running"))
        #expect(store.handle(Request(command: .stop)).message.hasPrefix("You had no timer"))
        #expect(store.running?.session == "a")

        store.handle(Request(command: .stop, session: "a"))
        #expect(store.running == nil)
    }

    @Test func sessionHeartbeatKeepsItsTimerAliveOutsideTheProjectFolder() {
        let visor = Project(name: "Visor")
        store.context.insert(visor)
        let entry = store.start(task: "Watch app", in: visor, source: .claude, at: t0, session: "a")
        store.heartbeat(cwd: "/tmp/tc-tests/unlinked", session: "b", at: t0 + 300)
        #expect(entry.lastActivity == t0)
        store.heartbeat(cwd: "/tmp/tc-tests/unlinked", session: "a", at: t0 + 600)
        #expect(entry.lastActivity == t0 + 600)
        store.pauseIfIdle(at: t0 + 600 + 11 * 60)
        #expect(entry.end == t0 + 600)
    }

    @Test func entriesAreListedEditedAddedAndDeletedByNumber() throws {
        let entry = store.start(task: "PIN-214", in: pinecrest, source: .claude, at: t0)
        store.stop(at: t0 + 600)
        let id = try #require(TimerStore.number(of: entry))
        #expect(store.entry(number: id) === entry)
        #expect(store.handle(Request(command: .entries)).message.contains("#\(id)  "))

        let later = (t0 + 1800).ISO8601Format()
        let edited = store.handle(Request(command: .edit, task: "PIN-215", id: id, end: later))
        #expect(edited.ok)
        #expect(entry.end == t0 + 1800)
        #expect(entry.task?.name == "PIN-215")
        #expect(entry.task?.project === pinecrest)

        #expect(!store.handle(Request(command: .edit, id: id, end: (t0 - 60).ISO8601Format())).ok)
        #expect(!store.handle(Request(command: .edit, project: "Nope", id: id)).ok)
        #expect(entry.end == t0 + 1800)

        let added = store.handle(Request(command: .add, task: "Reunião", project: "Pinecrest", start: (t0 + 3600).ISO8601Format(), end: (t0 + 5400).ISO8601Format()))
        #expect(added.ok)
        #expect(pinecrest.taskList.first { $0.name == "Reunião" }?.entryList.first?.source == .manual)

        #expect(store.handle(Request(command: .delete, id: id)).ok)
        #expect(store.entry(number: id) == nil)
        #expect(!store.handle(Request(command: .edit, id: id, end: "now")).ok)
    }

    @Test func entryTimesReadClockTimesOnTheGivenDay() throws {
        let day = Calendar.current.startOfDay(for: t0)
        #expect(TimerStore.time("now", on: day, now: t0) == t0)
        #expect(TimerStore.time("14:30", on: t0) == day + 14.5 * 3600)
        #expect(TimerStore.time(TimerStore.stamp.string(from: t0), on: .now) == TimerStore.stamp.date(from: TimerStore.stamp.string(from: t0)))
        #expect(TimerStore.time("25:00", on: t0) == nil)
        #expect(TimerStore.time("ontem", on: t0) == nil)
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

        #expect(report.clockSeconds == 5400 + 1800)
        #expect(report.projects.map(\.parallelSeconds) == [1800, 1800])

        let lines = report.csv(now: t0 + 9000).split(separator: "\n")
        #expect(lines.count == 4)
        #expect(lines[0] == "Date;Start time;End time;Project;Task;Hours;Amount (R$);Hours in parallel")
        #expect(lines.contains { $0.hasSuffix(";Pinecrest;\"Tela \"\"metas\"\"\";1,50;180,00;0,50") })
        #expect(lines.contains { $0.contains(";\"Sem; valor\";Landing;0,50;") })
    }
}

@MainActor
struct ParallelTests {
    @Test func overlapGivesEachSpansSharedTimeAndTheClockTime() {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let spans = [DateInterval(start: t0, duration: 7200), DateInterval(start: t0 + 3600, duration: 3600), DateInterval(start: t0 + 9000, duration: 600)]
        let result = Report.overlap(spans)
        #expect(result.each == [3600, 3600, 0])
        #expect(result.clock == 7200 + 600)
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

        #expect(store.importEntries(entries).message == "Imported 3 entries")
        #expect(store.projects.count == 1)
        let pinecrest = try #require(store.project(named: "Pinecrest"))
        #expect(pinecrest.hourlyRate == 80)
        #expect(pinecrest.taskList.map(\.name).sorted() == ["Desenvolvimento do app", "Reunião semanal"])
        #expect(pinecrest.total(at: t0) == 3 * 3600)

        let again = store.importEntries(entries + [ImportedEntry(project: "Pinecrest", task: "Reunião semanal", start: t0 + 172_800, end: t0 + 176_400)])
        #expect(again.message == "Imported 1 entry, 3 were already in TimeCounter")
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

@MainActor
struct UsageTests {
    let root = FileManager.default.temporaryDirectory.appending(path: "tc-usage-\(UUID().uuidString)")

    func write(_ name: String, _ lines: [String], append: Bool = false) throws {
        let url = root.appending(path: name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let text = lines.map { $0 + "\n" }.joined()
        if append, let handle = try? FileHandle(forWritingTo: url) {
            try handle.seekToEnd()
            try handle.write(contentsOf: Data(text.utf8))
            try handle.close()
        } else {
            try Data(text.utf8).write(to: url)
        }
    }

    func assistant(_ id: String, input: Int, output: Int, model: String = "claude-opus-5-5") -> String {
        #"{"type":"assistant","cwd":"/tmp/tc-tests/pinecrest","timestamp":"2026-12-10T14:00:00.123Z","message":{"id":"\#(id)","model":"\#(model)","usage":{"input_tokens":\#(input),"output_tokens":\#(output),"cache_read_input_tokens":100,"cache_creation_input_tokens":10}}}"#
    }

    @Test func claudeLogsCountEachMessageOnceAndOnlyReadNewLines() throws {
        let claude = root.appending(path: "claude"), codex = root.appending(path: "codex")
        try write("claude/p/session.jsonl", [
            assistant("msg_1", input: 5, output: 40),
            assistant("msg_1", input: 5, output: 40), // the same reply split in two lines
            #"{"type":"user","cwd":"/tmp/tc-tests/pinecrest","timestamp":"2026-12-10T14:00:01Z","message":{"role":"user"}}"#,
            assistant("msg_2", input: 1, output: 0, model: "<synthetic>"),
        ])
        var state = UsageScanState()
        let first = UsageReader.scan(&state, claudeRoot: claude, codexRoot: codex)
        #expect(first == [UsageDelta(provider: "Claude Code", model: "claude-opus-5-5", cwd: "/tmp/tc-tests/pinecrest",
                                     date: first.first?.date ?? .now, input: 5, output: 40, cached: 110)])
        #expect(UsageReader.scan(&state, claudeRoot: claude, codexRoot: codex).isEmpty)

        try write("claude/p/session.jsonl", [assistant("msg_3", input: 2, output: 3)], append: true)
        // A resumed session repeats old messages in a new file.
        try write("claude/p/resumed.jsonl", [assistant("msg_1", input: 5, output: 40)])
        let second = UsageReader.scan(&state, claudeRoot: claude, codexRoot: codex)
        #expect(second.map(\.output) == [3])
    }

    @Test func codexTotalsBecomeDeltas() throws {
        func tokens(_ input: Int, _ cached: Int, _ output: Int) -> String {
            #"{"timestamp":"2026-12-10T15:00:00.000Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":\#(input),"cached_input_tokens":\#(cached),"output_tokens":\#(output)}}}}"#
        }
        try write("codex/2026/12/10/rollout-1.jsonl", [
            #"{"timestamp":"2026-12-10T15:00:00.000Z","type":"session_meta","payload":{"cwd":"/tmp/tc-tests/pinecrest"}}"#,
            #"{"timestamp":"2026-12-10T15:00:00.000Z","type":"turn_context","payload":{"cwd":"/tmp/tc-tests/pinecrest","model":"gpt-5-codex"}}"#,
            tokens(100, 30, 20),
            tokens(100, 30, 20), // only the rate limits changed
            tokens(250, 80, 50),
        ])
        var state = UsageScanState()
        let deltas = UsageReader.scan(&state, claudeRoot: root.appending(path: "claude"), codexRoot: root.appending(path: "codex"))
        #expect(deltas.map { [$0.input, $0.output, $0.cached] } == [[70, 20, 30], [100, 30, 50]])
        #expect(deltas.allSatisfy { $0.model == "gpt-5-codex" && $0.provider == "Codex" })
    }

    @Test func usageAddsUpPerDayAndSkipsProvidersReadFromLogs() throws {
        let store = TimerStore(container: try ModelContainer(for: timeCounterSchema, configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)))
        let project = Project(name: "Pinecrest", folderPath: "/tmp/tc-tests/pinecrest")
        store.context.insert(project)
        let day = Date(timeIntervalSince1970: 1_800_000_000)
        let delta = UsageDelta(provider: "Claude Code", model: "claude-opus-5-5", cwd: "/tmp/tc-tests/pinecrest/app", date: day, input: 5, output: 40, cached: 110)
        store.addUsage([delta, delta, UsageDelta(provider: "Claude Code", model: "x", cwd: "/elsewhere", date: day, input: 1)])
        let rows = try store.context.fetch(FetchDescriptor<AIUsage>())
        #expect(rows.filter { $0.project == project }.map(\.totalTokens) == [310])

        let later = Project(name: "Greenfield", folderPath: "/elsewhere")
        store.context.insert(later)
        store.attachUnlinkedUsage()
        #expect(later.usage?.map(\.inputTokens) == [1])

        let cwd = "/tmp/tc-tests/pinecrest"
        #expect(store.handle(Request(command: .usage, cwd: cwd, usage: UsageReport(provider: "claude", tokens: 99))).message.contains("already reads"))
        let cursor = store.handle(Request(command: .usage, cwd: cwd, usage: UsageReport(provider: "cursor", tokens: 1200)))
        #expect(cursor.ok)
        #expect(try store.context.fetch(FetchDescriptor<AIUsage>()).contains { $0.provider == "Cursor" && $0.inputTokens == 1200 })
    }

    @Test func summaryGroupsByAIAndModelAndKeepsUnlinkedApart() throws {
        let store = TimerStore(container: try ModelContainer(for: timeCounterSchema, configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)))
        let pinecrest = Project(name: "Pinecrest"), greenfield = Project(name: "Greenfield")
        let day = Calendar.current.startOfDay(for: Date(timeIntervalSince1970: 1_800_000_000))
        func row(_ provider: String, _ model: String, _ project: Project?, _ input: Int, _ output: Int, cached: Int = 0, day: Date = day) {
            let usage = AIUsage(provider: provider, model: model, day: day, folder: "/x", project: project)
            usage.inputTokens = input
            usage.outputTokens = output
            usage.cachedTokens = cached
            store.context.insert(usage)
        }
        row("Claude Code", "opus", pinecrest, 10, 90, cached: 5_000)
        row("Claude Code", "haiku", pinecrest, 5, 15)
        row("Claude Code", "opus", greenfield, 0, 200)
        row("Codex", "gpt", pinecrest, 300, 50)
        row("Cursor", "", pinecrest, 0, 0)
        row("Claude Code", "opus", nil, 1, 9)
        row("Claude Code", "opus", pinecrest, 1_000, 0, day: day.addingTimeInterval(86_400 * 8))
        let usage = try store.context.fetch(FetchDescriptor<AIUsage>())
        let week = DateInterval(start: day, duration: 7 * 86_400)

        let all = AISummary(usage: usage, interval: week)
        #expect(all.providers.map(\.name) == ["Codex", "Claude Code", "Cursor"])
        #expect(all.providers[1].tokens == 320)
        #expect(all.providers[1].models.map(\.name) == ["opus", "haiku"])
        #expect(all.cached == 5_000)
        #expect(all.unlinkedTokens == 10)

        let one = AISummary(usage: usage, interval: week, project: greenfield)
        #expect(one.providers.map(\.name) == ["Claude Code"])
        #expect(one.tokens == 200)
    }
}

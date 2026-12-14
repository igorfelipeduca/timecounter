import Foundation

/// The `timecounter` skill written into each AI agent's global skills folder, so any agent knows the command.
nonisolated enum AgentSkill {
    struct Agent {
        var name: String
        /// The agent's own folder; the skill is only written when it exists.
        var home: URL
        var skillURL: URL { home.appending(path: "skills/timecounter/SKILL.md") }
    }

    static var agents: [Agent] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return [
            Agent(name: "Claude Code", home: home.appending(path: ".claude")),
            Agent(name: "Codex", home: home.appending(path: ".codex")),
            Agent(name: "Cursor", home: home.appending(path: ".cursor")),
        ]
    }

    static var installedAgents: [Agent] {
        agents.filter { FileManager.default.fileExists(atPath: $0.home.path) }
    }

    /// True when every agent on this Mac has the current skill.
    static var isInstalled: Bool {
        let expected = text(command: ClaudeSetup.linkURL.path)
        return installedAgents.allSatisfy { (try? String(contentsOf: $0.skillURL, encoding: .utf8)) == expected }
    }

    static func install() throws {
        let content = Data(text(command: ClaudeSetup.linkURL.path).utf8)
        for agent in installedAgents {
            try FileManager.default.createDirectory(at: agent.skillURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try content.write(to: agent.skillURL, options: .atomic)
        }
    }

    static func text(command: String) -> String {
        """
        ---
        name: timecounter
        description: Track work time and AI token usage in TimeCounter, the user's macOS time tracker. Use when starting or finishing work on a task, when the user asks what is being timed or how long something took, and at the end of a work session to report the tokens you spent.
        ---

        # TimeCounter

        TimeCounter counts the user's work time per project and task, and the tokens each AI spends per project. Use it through the `timecounter` command at `\(command)`. A project is linked to a folder, so commands run from the project's folder find it on their own.

        ## Timer

        - `timecounter status`: your timer, then the other timers running beside it.
        - `timecounter start "<task>"`: start timing a task in the current folder's project. It ends your previous timer. Use a short, recognisable name, like a ticket and its title: `timecounter start "ABC-214 Login screen"`. Add `-p "<project>"` to pick the project by name.
        - `timecounter stop`: stop timing.

        Each Claude Code session has its own timer, which runs beside the user's and other sessions' timers: `start` and `stop` only touch yours. Another task showing up in `status` is someone else's work in parallel, not a change to your timer.
        - `timecounter projects`: list projects with their folders and tasks.

        Start the timer when you begin working on a task and stop it when the task is done. When the work continues an existing task, reuse its name from `timecounter projects`.

        ## Fix entries

        When an entry is wrong (it ended too early, ran too long, or landed on the wrong task), fix it with these instead of touching TimeCounter's files:

        - `timecounter entries`: the latest entries, each with its number. `-p "<project>"` shows one project, `-n <count>` shows more.
        - `timecounter edit <number> --start <time> --end <time> --task "<task>" -p "<project>"`: change any of them. A time is `now`, `14:30` (on the entry's own day) or `2026-12-14 14:30`.
        - `timecounter add "<task>" --start <time> --end <time>`: add a finished entry that's missing.
        - `timecounter delete <number>`: delete an entry.

        ## Report the tokens you spent

        At the end of a work session, report your usage:

            timecounter usage --provider "<your product name>" --model "<model>" --input <input tokens> --output <output tokens>

        Use `--tokens <n>` when you only know the total. When you don't know your tokens, run it without them: TimeCounter still records which AI worked on the project. Claude Code and Codex don't need to report, because TimeCounter reads their session logs.

        If a command says the folder isn't linked to any project, tell the user and ask which project to use. Don't create projects or tasks the user didn't ask for, other than the task you are timing.

        """
    }
}

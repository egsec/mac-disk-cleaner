import AppKit

/// A snapshot of running apps and processes, used to avoid deleting files that are in use.
struct RunningThings: Sendable {
    let bundleIDs: Set<String>
    let commandLines: [String]
    /// Folders that processes work in, or nil if they could not be read.
    let workingDirectories: [String]?
    /// False when the process list could not be read. Items that depend on it are then blocked.
    let isComplete: Bool
    private let programs: Set<String>

    init(bundleIDs: Set<String> = [], commandLines: [String] = [], workingDirectories: [String]? = [], isComplete: Bool = true) {
        self.bundleIDs = bundleIDs
        self.commandLines = commandLines
        self.workingDirectories = workingDirectories
        self.isComplete = isComplete
        programs = Set(commandLines.flatMap(Self.programs))
    }

    static func current() -> RunningThings {
        let ids = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        let ps = Shell.run("/bin/ps", ["-axww", "-o", "args="], environment: Shell.utf8, timeout: 10)
        let lines = ps?.output.split(separator: "\n").map(String.init) ?? []
        return RunningThings(bundleIDs: ids, commandLines: lines, workingDirectories: Worktrees.workingDirectories(),
                             isComplete: ps?.status == 0 && !lines.isEmpty)
    }

    func isRunning(process name: String) -> Bool { programs.contains(name) }

    /// Names of the program and of the script an interpreter runs, as in "node /opt/bin/npm install",
    /// "python3 -m pip" or "ruby -W1 /opt/homebrew/brew.rb".
    private static func programs(in line: String) -> [String] {
        // "npm exec" stays open as the parent of every npx tool and MCP server; it installs nothing by then.
        if line.hasPrefix("npm exec ") { return [] }
        let words = line.split(separator: " ")
        guard let program = words.first else { return [] }
        var found = [program]
        var followsOption = false
        for word in words.dropFirst() {
            if word.hasPrefix("-") { followsOption = true; continue }
            found.append(word)
            // The word after an option may be its value, so the script can still follow.
            if !followsOption { break }
            followsOption = false
        }
        return found.map { word in
            let name = (String(word) as NSString).lastPathComponent
            for ending in ["-cli.js", ".js"] where name.hasSuffix(ending) { return String(name.dropLast(ending.count)) }
            return name
        }
    }

    func mentions(_ text: String) -> Bool { commandLines.contains { $0.contains(text) } }

    /// True if a command line names the folder or something in it. Interpreters close a script once it is
    /// loaded, so a running server may have no open file in its own folder.
    func names(folder: String) -> Bool {
        let folder = folder.lowercased()
        return commandLines.contains { line in
            let line = line.lowercased()
            return line.hasSuffix(folder) || ["/", " ", ":", ",", "\"", "'"].contains { line.contains(folder + $0) }
        }
    }

    /// The first thing that has to finish before the item can be cleaned.
    func blocker(for item: CleanupItem) -> String? {
        if let app = item.blockingApps.first(where: { bundleIDs.contains($0.bundleID) }) { return app.name }
        if item.blockingProcesses.isEmpty && !item.checksPathsInUse { return nil }
        guard isComplete else { return t("Çalışan işlemler okunamadı", "Running processes could not be read") }
        if let name = item.blockingProcesses.first(where: { isRunning(process: $0) || ($0 == "gradle" && mentions("GradleDaemon")) }) {
            return name
        }
        let removesRoots = switch item.action { case .removeRoots, .removeWorktree, .removeModel: true; default: false }
        if removesRoots, item.checksPathsInUse,
           item.roots.contains(where: { mentions($0 + "/") }) { return item.title }
        if let project = item.project {
            guard let workingDirectories else { return t("Çalışan işlemler okunamadı", "Running processes could not be read") }
            if workingDirectories.contains(where: { PathGuard.same($0, project) || PathGuard.isInside($0, project) }) {
                return t("bu klasörde çalışan bir işlem", "a process working in this folder")
            }
        }
        return nil
    }
}

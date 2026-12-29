import Foundation

/// Finds git worktrees that AI coding agents left behind. One is only offered for deletion if
/// everything in it also exists somewhere else.
struct Worktrees: Sendable {
    let home: String
    var git: String? = DeveloperTools.git
    var now = Date()
    /// Worktrees touched more recently may still be in use.
    var quietDays = 3

    /// Agents keep worktrees in "<one of these>/worktrees", in the home folder or in the repository.
    static let agentFolders = [".claude", ".codex", ".cursor"]

    struct Location: Equatable, Sendable {
        let path: String
        /// The repository's folder for this worktree: ".git/worktrees/<name>".
        let admin: String
        /// The ".git" folder all worktrees share.
        let common: String
        var mainCheckout: String? {
            (common as NSString).lastPathComponent == ".git" ? (common as NSString).deletingLastPathComponent : nil
        }
    }

    /// Accepts a folder only if it lies in an agent's worktree folder, and it and the repository point at each other.
    static func locate(_ path: String) -> Location? {
        guard let real = PathGuard.canonical(path), Disk.isDirectory(real), isInAgentFolder(real),
              let link = text(real + "/.git"), link.hasPrefix("gitdir: "),
              let admin = resolve(String(link.dropFirst(8)), from: real) else { return nil }
        let parent = (admin as NSString).deletingLastPathComponent
        guard (parent as NSString).lastPathComponent == "worktrees",
              let back = text(admin + "/gitdir"), resolve(back, from: admin) == real + "/.git" else { return nil }
        return Location(path: real, admin: admin, common: (parent as NSString).deletingLastPathComponent)
    }

    static func isInAgentFolder(_ path: String) -> Bool {
        let parts = path.split(separator: "/").map(String.init)
        return parts.indices.contains { agentFolders.contains(parts[$0]) && $0 + 2 < parts.count && parts[$0 + 1] == "worktrees" }
    }

    private static func text(_ file: String) -> String? {
        var info = stat()
        guard lstat(file, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        return (try? String(contentsOfFile: file, encoding: .utf8))?.trimmingCharacters(in: .newlines)
    }

    private static func resolve(_ path: String, from folder: String) -> String? {
        PathGuard.canonical(path.hasPrefix("/") ? path : folder + "/" + path)
    }

    // MARK: Finding

    func items(projectFolders: [String]) -> [CleanupItem] {
        guard git != nil else { return [] }
        let repositories = Catalog.unique(projectFolders).flatMap { ProjectScanner(olderThanDays: 0).projects(in: $0, depth: 0) }
        let holders = ([home] + repositories).flatMap { base in Self.agentFolders.map { base + "/" + $0 + "/worktrees" } }
        let found = Catalog.unique(holders.filter(Disk.isDirectory)).flatMap { worktrees(in: $0, depth: 0) }
        guard !found.isEmpty else { return [] }
        let busy = Self.workingDirectories()
        return found.map { item(for: $0, workingDirectories: busy) }
    }

    /// Codex nests worktrees one level down, and branch names may contain slashes.
    private func worktrees(in folder: String, depth: Int) -> [Location] {
        Disk.children(folder).filter(Disk.isDirectory).flatMap { child -> [Location] in
            if let location = Self.locate(child) { return [location] }
            return depth < 2 && !FileManager.default.fileExists(atPath: child + "/.git") ? worktrees(in: child, depth: depth + 1) : []
        }
    }

    private func item(for location: Location, workingDirectories: [String]?) -> CleanupItem {
        let folder = location.path as NSString
        let repository = ((location.mainCheckout ?? location.common) as NSString).lastPathComponent
        // Codex names the inner folder after the repository; the outer one tells them apart.
        let name = folder.lastPathComponent == repository
            ? (folder.deletingLastPathComponent as NSString).lastPathComponent : folder.lastPathComponent
        var item = CleanupItem(
            id: "worktree:" + location.path, category: .worktrees, title: repository + " · " + name,
            detail: t("Commit'leri uzak depoda olan kopya. git worktree remove ile kaldırılır; dal ve ana klasör kalır.",
                      "A copy whose commits are on the remote. Removed with git worktree remove; the branch and main folder stay."),
            roots: [location.path], action: .removeWorktree, checksPathsInUse: true, selectedByDefault: false)
        item.keepReason = keepReason(location, workingDirectories: workingDirectories)
        if item.keepReason != nil {
            item.detail = t("Bir AI agent'ının çalışma kopyası. Gust buna dokunmaz.", "A working copy of an AI agent. Gust leaves it alone.")
        }
        return item
    }

    // MARK: Safety

    /// Files git ignores that a tool can create again.
    private static let rebuildable = Set(ProjectScanner.artifactMarkers.keys).union([
        "dist", "out", "coverage", "DerivedData", "__pycache__", ".cache", ".vite", ".pytest_cache", ".mypy_cache",
        ".ruff_cache", ".eslintcache", ".DS_Store", "next-env.d.ts",
    ])

    /// Returns nil if the worktree can go. Anything that cannot be checked counts as a reason to keep it.
    func keepReason(_ location: Location, workingDirectories: [String]?) -> String? {
        let unreadable = t("git durumu okunamadı", "its git state could not be read")
        let fm = FileManager.default
        if fm.fileExists(atPath: location.admin + "/locked") { return t("kilitli", "it is locked") }
        let unfinished = ["rebase-merge", "rebase-apply", "MERGE_HEAD", "CHERRY_PICK_HEAD", "REVERT_HEAD", "BISECT_LOG"]
        if unfinished.contains(where: { fm.fileExists(atPath: location.admin + "/" + $0) }) {
            return t("yarım kalmış bir git işlemi var", "a git operation is unfinished")
        }
        guard let workingDirectories else { return t("çalışan işlemler okunamadı", "running processes could not be read") }
        if workingDirectories.contains(where: { PathGuard.same($0, location.path) || PathGuard.isInside($0, location.path) }) {
            return t("bir işlem bu klasörde çalışıyor", "a process is working in it")
        }

        guard let changes = run(["status", "--porcelain", "-z", "--untracked-files=all", "--ignore-submodules=none"], in: location.path),
              let flags = run(["ls-files", "-v", "-z"], in: location.path),
              let ignored = run(["ls-files", "-z", "--others", "--ignored", "--exclude-standard", "--directory"], in: location.path),
              let unpushed = run(["rev-list", "--count", "HEAD", "--not", "--remotes"], in: location.path)
        else { return unreadable }
        // Lowercase letters and S mark files whose changes git status does not report.
        let hidden = flags.split(separator: "\0").contains { $0.first?.isLowercase == true || $0.first == "S" }
        if !changes.isEmpty || hidden { return t("commit edilmemiş değişiklik var", "it has uncommitted changes") }
        guard let count = Int(unpushed.trimmingCharacters(in: .whitespacesAndNewlines)) else { return unreadable }
        if count > 0 { return t("push'lanmamış \(count) commit var", "it has \(count) unpushed commits") }
        if let file = ignored.split(separator: "\0").map(String.init).first(where: { !isReplaceable($0, in: location) }) {
            return t("yalnızca burada olan dosya var: \(file)", "it has a file that exists only here: \(file)")
        }

        var newest = Disk.measure(location.path, skip: Self.rebuildable).newest
        for file in ["HEAD", "logs/HEAD"] { newest = max(newest, Disk.measure(location.admin + "/" + file).newest) }
        if now.timeIntervalSince(newest) < Double(quietDays) * 86_400 {
            return t("son \(quietDays) günde kullanıldı", "it was used in the last \(quietDays) days")
        }
        return nil
    }

    /// Build output, or a file such as .env that is identical in the main checkout.
    private func isReplaceable(_ entry: String, in location: Location) -> Bool {
        let name = (entry as NSString).lastPathComponent
        if Self.rebuildable.contains(name) || name.hasSuffix(".log") || name.hasSuffix(".tsbuildinfo") || name.hasSuffix(".pyc") { return true }
        guard !entry.hasSuffix("/"), let main = location.mainCheckout else { return false }
        return FileManager.default.contentsEqual(atPath: location.path + "/" + entry, andPath: main + "/" + entry)
    }

    private func run(_ arguments: [String], in folder: String) -> String? {
        // fsmonitor is switched off because a repository's config could make it run a program.
        guard let git, let r = Shell.run(git, ["-c", "core.fsmonitor=false", "-C", folder] + arguments,
                                         environment: ["GIT_OPTIONAL_LOCKS": "0"], timeout: 60), r.status == 0 else { return nil }
        return r.output
    }

    /// Folders that running processes work in. An agent's worktree does not show up in its command line.
    static func workingDirectories() -> [String]? {
        guard let r = Shell.run("/usr/sbin/lsof", ["-w", "-a", "-u", String(getuid()), "-d", "cwd", "-Fn"],
                                environment: Shell.utf8, timeout: 20) else { return nil }
        let folders = r.output.split(separator: "\n").filter { $0.hasPrefix("n/") }.map { String($0.dropFirst()) }
        return folders.isEmpty ? nil : folders
    }

    // MARK: Removing

    /// Checks everything again, then lets git remove the worktree. Without --force git refuses to delete changes as well.
    func remove(_ path: String, workingDirectories: [String]? = Self.workingDirectories()) -> Bool {
        guard let git, let location = Self.locate(path), keepReason(location, workingDirectories: workingDirectories) == nil else { return false }
        let r = Shell.run(git, ["-c", "core.fsmonitor=false", "--git-dir=" + location.common, "worktree", "remove", location.path], timeout: 600)
        return r?.status == 0 && !FileManager.default.fileExists(atPath: location.path)
    }
}

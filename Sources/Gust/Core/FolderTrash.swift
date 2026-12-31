import Foundation

/// Track original paths across scans and multiple trips to the Trash.
struct TrashedFolders: Equatable, Sendable {
    private var paths: Set<String> = []
    var isEmpty: Bool { paths.isEmpty }
    var restored: Set<String> { paths.filter(Disk.isDirectory) }
    mutating func record(_ moved: Set<String>) { paths.formUnion(moved) }
    mutating func didScan(_ restored: Set<String>) { paths.subtract(restored) }
}

struct TrashOutcome: Equatable, Sendable {
    var moved: [String] = []
    var bytes: Int64 = 0
    var inUse: [String] = []
    var failed: [String] = []
}

/// Moves big folders to the Trash. They may hold settings or data that no tool can create again,
/// so unlike caches they are not deleted for good.
struct FolderTrash: Sendable {
    let pathGuard: PathGuard
    let projectFolders: [String]
    /// What the sweep list covers. It clears these with checks of its own, such as keeping browser profiles.
    let cleanable: [CleanupItem]
    private let moveToTrash: @Sendable (String) throws -> Void

    init(pathGuard: PathGuard, projectFolders: [String] = [], cleanable: [CleanupItem] = [],
         moveToTrash: @escaping @Sendable (String) throws -> Void = {
             try FileManager.default.trashItem(at: URL(fileURLWithPath: $0), resultingItemURL: nil)
         }) {
        self.pathGuard = pathGuard
        self.projectFolders = projectFolders.map { PathGuard.canonical($0) ?? $0 }
        self.cleanable = cleanable
        self.moveToTrash = moveToTrash
    }

    /// Returns the path without symlinks, or nil if the folder has to stay.
    func approve(_ path: String) -> String? {
        guard let real = try? pathGuard.checkBigFolder(path) else { return nil }
        if projectFolders.contains(where: { PathGuard.same($0, real) || PathGuard.isInside(real, $0) || PathGuard.isInside($0, real) }) {
            return nil
        }
        // The data folder of an app may go as a whole even though the sweep list covers the caches in it.
        let isAppData = PathGuard.isInside(real, pathGuard.home + "/Library/Application Support")
        let isCovered = cleanable.flatMap(\.roots).contains {
            PathGuard.same($0, real) || PathGuard.isInside(real, $0) || (!isAppData && PathGuard.isInside($0, real))
        }
        return isCovered ? nil : real
    }

    /// - Parameters:
    ///   - openFiles: read after measuring, which can take a while. Nil means they could not be read.
    ///   - running: read at the same moment.
    func move(_ paths: [String], openFiles: () -> [String]? = Self.openFiles,
              running: () -> RunningThings = RunningThings.current) -> TrashOutcome {
        var outcome = TrashOutcome()
        let sizes = paths.map { ($0, Disk.measure($0).bytes) }
        let (open, running) = (openFiles(), running())
        for (path, bytes) in sizes {
            guard let real = approve(path), let open, running.isComplete else { outcome.failed.append(path); continue }
            let isOpen = open.contains { PathGuard.same($0, real) || PathGuard.isInside($0, real) }
            let isBlocked = cleanable.contains { item in
                item.roots.contains { PathGuard.isInside($0, real) } && running.blocker(for: item) != nil
            }
            if isOpen || isBlocked || running.names(folder: real) || running.names(folder: path) {
                outcome.inUse.append(path)
                continue
            }
            do {
                try moveToTrash(real)
                outcome.moved.append(path)
                outcome.bytes += bytes
            } catch { outcome.failed.append(path) }
        }
        return outcome
    }

    /// Files and working folders that the user's processes have open. Gust is left out, because it
    /// opens the folders it measures.
    static func openFiles() -> [String]? {
        // With -w, lsof exits with 0 unless something went wrong, and then the list may be cut short.
        guard let r = Shell.run("/usr/sbin/lsof", ["-w", "-n", "-P", "-u", String(getuid()), "-p", "^\(getpid())", "-Fn"],
                                environment: Shell.utf8, timeout: 30), r.status == 0 else { return nil }
        let files = r.output.split(separator: "\n").filter { $0.hasPrefix("n/") }.map { String($0.dropFirst()) }
        return files.isEmpty ? nil : files
    }
}

import Foundation

struct CleanupOutcome: Equatable, Sendable {
    var freed: Int64 = 0
    var skipped = 0
    /// How much free space really grew, once measured.
    var gained: Int64?
    var snapshots = 0
}

struct Cleaner: Sendable {
    let pathGuard: PathGuard
    var now = Date()
    var dormantDays = 30

    func measure(_ item: CleanupItem) -> Int64 {
        switch item.action {
        case .emptyRoots where item.entryPrefixes != nil:
            item.roots.flatMap { entries(of: item, in: $0) }.reduce(0) { $0 + Disk.measure($1).bytes }
        case .emptyRoots, .removeRoots, .removeWorktree, .removeModel:
            item.roots.reduce(0) { $0 + Disk.measure($1).bytes }
        case .emptyOlderThan(let days):
            item.roots.flatMap(Disk.children).reduce(0) { sum, entry in
                let m = Disk.measure(entry)
                return isOld(m, days: days) ? sum + m.bytes : sum
            }
        case .deleteUnavailableSimulators, .eraseSimulators:
            Simulators.bytes(for: item.action)
        case .deleteRuntime, .removeOllamaModel, .pruneDocker:
            // The tool that manages them reported the size.
            item.bytes
        }
    }

    /// Cleans one item. Anything that is in use, refused by the guard or fails to delete is skipped.
    func clean(_ item: CleanupItem, running: RunningThings) -> CleanupOutcome {
        guard running.blocker(for: item) == nil else { return CleanupOutcome(skipped: 1) }
        // simctl, Ollama and Docker do their own deleting and report what was freed.
        switch item.action {
        case .deleteRuntime(let key): return Simulators.deleteRuntime(key)
        case .removeOllamaModel(let name, let store): return Ollama().remove(name, store: store)
        case .pruneDocker(let part): return Docker().prune(part)
        default: break
        }
        let before = measure(item)
        var skipped = 0
        switch item.action {
        case .emptyRoots, .emptyOlderThan:
            for root in item.roots {
                guard (try? pathGuard.checkCache(root)) != nil else { skipped += 1; continue }
                for entry in entries(of: item, in: root) {
                    if case .emptyOlderThan(let days) = item.action, !isOld(Disk.measure(entry), days: days) { continue }
                    if item.checksPathsInUse, running.mentions(entry) { skipped += 1; continue }
                    if !remove(entry, inside: root) { skipped += 1 }
                }
            }
        case .removeRoots:
            // Work may have resumed since the scan, so the project has to pass again.
            let project = item.project.flatMap { ProjectScanner(olderThanDays: dormantDays, now: now).inspect($0) }
            for root in item.roots {
                guard project?.artifacts.contains(root) == true else { skipped += 1; continue }
                do {
                    try pathGuard.checkArtifact(root)
                    try FileManager.default.removeItem(atPath: root)
                } catch { skipped += 1 }
            }
        case .deleteUnavailableSimulators, .eraseSimulators:
            if !Simulators.perform(item.action) { skipped += 1 }
        case .removeWorktree:
            for root in item.roots where (try? pathGuard.checkWorktree(root)) == nil || !Worktrees(home: pathGuard.home, now: now).remove(root) {
                skipped += 1
            }
        case .removeModel(let store):
            for root in item.roots {
                do {
                    try pathGuard.checkModel(root, store: store)
                    if ModelStore.isOpen(root) { skipped += 1; continue }
                    try FileManager.default.removeItem(atPath: root)
                } catch { skipped += 1 }
            }
        case .deleteRuntime, .removeOllamaModel, .pruneDocker:
            break
        }
        return CleanupOutcome(freed: max(0, before - measure(item)), skipped: skipped)
    }

    private func entries(of item: CleanupItem, in root: String) -> [String] {
        guard let prefixes = item.entryPrefixes else { return Disk.children(root) }
        return Disk.children(root).filter { entry in
            let name = (entry as NSString).lastPathComponent
            return prefixes.contains { name.hasPrefix($0) }
        }
    }

    /// A folder without any files has no usable date, so it does not count as old.
    private func isOld(_ m: FolderMeasure, days: Int) -> Bool {
        m.newest > .distantPast && now.timeIntervalSince(m.newest) > Double(days) * 86_400
    }

    private func remove(_ entry: String, inside root: String) -> Bool {
        do {
            // The root is checked again for every entry, in case it was swapped for a symlink meanwhile.
            try pathGuard.checkCache(root)
            // A symlink inside a cache is removed as a link; its target is not touched.
            if Disk.isDirectory(entry) { try pathGuard.checkCache(entry) }
            try FileManager.default.removeItem(atPath: entry)
            return true
        } catch { return false }
    }
}

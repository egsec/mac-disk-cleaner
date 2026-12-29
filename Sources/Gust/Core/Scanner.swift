import Foundation

/// Runs a scan and reports each item as soon as it is measured.
struct Scanner: Sendable {
    enum Event: Sendable {
        case item(CleanupItem)
        case toolPaths(ToolPaths)
    }

    let home: String
    var projectFolders: [String] = []
    var dormantDays = 30
    /// Paths from an earlier scan. Asking the tools again takes a second or more, so that runs alongside.
    var toolPaths = ToolPaths()

    /// Smaller items only add noise to the list.
    static let minimumBytes: Int64 = 1_000_000

    func events() -> AsyncStream<Event> {
        AsyncStream { continuation in
            Task.detached(priority: .userInitiated) {
                let running = RunningThings.current()
                let pathGuard = PathGuard(home: home, extraRoots: [Catalog.claudeScratch])
                let cleaner = Cleaner(pathGuard: pathGuard)
                @Sendable func report(_ item: CleanupItem) {
                    var item = item
                    let allowed = item.roots.filter { (try? pathGuard.check($0, for: item.action)) != nil }
                    if !allowed.isEmpty {
                        item.roots = allowed
                    } else if !item.roots.isEmpty, item.keepReason == nil {
                        item.keepReason = t("ev klasörünün dışında veya korunan bir klasörde", "it is outside your home folder or in a protected one")
                    }
                    item.bytes = cleaner.measure(item)
                    // An Ollama model that shares all its files frees nothing by itself, but should still be listed.
                    guard item.bytes >= Self.minimumBytes || item.id.hasPrefix("ollama:") else { return }
                    item.blockedBy = running.blocker(for: item)
                    continuation.yield(.item(item))
                }
                let known = Catalog(home: home, tools: toolPaths).items()
                await withTaskGroup(of: Void.self) { group in
                    for item in known { group.addTask { report(item) } }
                    group.addTask {
                        for project in ProjectScanner(olderThanDays: dormantDays).scan(projectFolders) {
                            report(ProjectScanner.item(for: project))
                        }
                    }
                    group.addTask { Simulators.runtimeItems().forEach(report) }
                    group.addTask { Docker().items().forEach(report) }
                    group.addTask { ModelStore(home: home, tools: toolPaths).items().forEach(report) }
                    group.addTask { Worktrees(home: home).items(projectFolders: projectFolders).forEach(report) }
                    group.addTask {
                        let resolved = ToolPaths.resolve()
                        guard !resolved.values.isEmpty, resolved != toolPaths else { return }
                        continuation.yield(.toolPaths(resolved))
                        for item in Catalog(home: home, tools: resolved).items()
                        where known.first(where: { $0.id == item.id })?.roots != item.roots { report(item) }
                        ModelStore(home: home, tools: resolved).items().forEach(report)
                    }
                }
                continuation.finish()
            }
        }
    }

    /// Waits for the whole scan. Largest item first.
    func items() async -> [CleanupItem] {
        var found: [String: CleanupItem] = [:]
        for await case .item(let item) in events() { found[item.id] = item }
        return found.values.sorted { $0.bytes > $1.bytes }
    }
}

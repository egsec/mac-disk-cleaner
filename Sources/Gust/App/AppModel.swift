import AppKit
import Observation

@MainActor @Observable
final class AppModel {
    enum Phase: Equatable {
        case ready, confirming
        case sweeping(done: Int, total: Int, title: String)
        case finished(CleanupOutcome)
    }
    private struct SavedScan: Codable {
        var items: [CleanupItem]
        var selection: Set<String>
        var toolPaths: ToolPaths
        /// Missing in data saved by older builds.
        var deselected: Set<String>?
    }

    var phase: Phase = .ready
    private(set) var isScanning = false
    var items: [CleanupItem] = []
    var selection: Set<String> = [] { didSet { if !isScanning { save() } } }
    var space: DiskSpace? { didSet { if space != oldValue { onSpaceChange() } } }
    var bigFolders: [BigFolder]?
    /// Nil until there is an older record to compare with.
    var growth: GrowthReport?
    /// Paths in the big folders window that may go to the Trash, and the ones ticked there.
    var trashableFolders: Set<String> = []
    var selectedFolders: Set<String> = []
    private(set) var isTrashing = false
    var trashOutcome: TrashOutcome?
    private(set) var trashedFolders = TrashedFolders()
    /// Full sizes from the last scan of big folders.
    var folderSizes: [String: Int64] = [:]
    let notifications = Notifications()
    var projectFolders: [String] {
        didSet { UserDefaults.standard.set(projectFolders, forKey: Preferences.projectFolders) }
    }
    /// Items the user never wants to see: identifier and title.
    var hidden: [String: String] {
        didSet { UserDefaults.standard.set(hidden, forKey: Preferences.hiddenItems) }
    }
    private(set) var history: [CleanRecord] {
        didSet { UserDefaults.standard.set(try? JSONEncoder().encode(history), forKey: Preferences.history) }
    }
    var wantsAlerts: Bool {
        didSet { UserDefaults.standard.set(wantsAlerts, forKey: Preferences.alertsEnabled) }
    }

    /// Set while rendering sample data, so that opening the popover does not replace it.
    @ObservationIgnored var showsSampleData = false
    @ObservationIgnored var onSpaceChange: () -> Void = {}
    /// Default items the user unticked. Remembered while they are off the list, so they do not come back ticked.
    @ObservationIgnored private var deselected: Set<String> = []
    @ObservationIgnored private var isPopoverOpen = false
    @ObservationIgnored private var scanTask: Task<Void, Never>?
    @ObservationIgnored private var toolPaths = ToolPaths()
    @ObservationIgnored private var lastScan = Date.distantPast
    /// Goes up when a scan starts or a sweep begins. Results of an older scan are ignored.
    @ObservationIgnored private var generation = 0
    /// Goes up when a scan of big folders starts. Results of an older one are ignored.
    @ObservationIgnored private var folderScan = 0
    /// Goes up when a move to the Trash starts and when it ends. Sizes measured across either are out of date.
    @ObservationIgnored private var folderMoves = 0
    @ObservationIgnored private var monitor: Task<Void, Never>?
    @ObservationIgnored private let home = PathGuard.canonical(NSHomeDirectory()) ?? NSHomeDirectory()

    init() {
        let defaults = UserDefaults.standard
        projectFolders = defaults.stringArray(forKey: Preferences.projectFolders) ?? []
        hidden = defaults.dictionary(forKey: Preferences.hiddenItems) as? [String: String] ?? [:]
        wantsAlerts = defaults.bool(forKey: Preferences.alertsEnabled)
        history = defaults.data(forKey: Preferences.history).flatMap { try? JSONDecoder().decode([CleanRecord].self, from: $0) } ?? []
        space = DiskSpace.current()
        // The last results are shown right away and updated by the scan that follows.
        if let saved = defaults.data(forKey: Preferences.savedScan).flatMap({ try? JSONDecoder().decode(SavedScan.self, from: $0) }) {
            items = saved.items.filter { hidden[$0.id] == nil }
            deselected = saved.deselected
                ?? Set(saved.items.filter { $0.selectedByDefault && !saved.selection.contains($0.id) }.map(\.id))
            selection = saved.selection
            toolPaths = saved.toolPaths
        }
    }

    var totalFreed: Int64 { history.reduce(0) { $0 + $1.bytes } }
    var selectedItems: [CleanupItem] { items.filter { selection.contains($0.id) && $0.isSelectable } }
    var selectedBytes: Int64 { selectedItems.reduce(0) { $0 + $1.bytes } }
    /// Leaves out what Gust refuses to delete.
    var foundBytes: Int64 { items.filter { $0.keepReason == nil }.reduce(0) { $0 + $1.bytes } }
    private var dormantDays: Int { max(1, UserDefaults.standard.integer(forKey: Preferences.dormantDays)) }
    var isSweeping: Bool { if case .sweeping = phase { true } else { false } }
    var alertsAreActive: Bool { wantsAlerts && notifications.permission == .allowed }

    private func save() {
        guard !showsSampleData else { return }
        let saved = SavedScan(items: items, selection: selection, toolPaths: toolPaths, deselected: deselected)
        UserDefaults.standard.set(try? JSONEncoder().encode(saved), forKey: Preferences.savedScan)
    }

    // MARK: Monitoring

    func start() {
        guard monitor == nil else { return }
        scan()
        monitor = Task { [weak self] in
            await self?.notifications.refresh()
            while !Task.isCancelled {
                await self?.checkSpace()
                await self?.autoCleanIfDue()
                await self?.recordSizesIfDue()
                try? await Task.sleep(for: .seconds(60))
            }
        }
    }

    private func checkSpace() async {
        space = DiskSpace.current()
        let defaults = UserDefaults.standard
        guard let space, wantsAlerts,
              Notifications.shouldAlert(free: space.free, thresholdGB: defaults.integer(forKey: Preferences.thresholdGB),
                                        lastAlert: defaults.object(forKey: Preferences.lastAlert) as? Date) else { return }
        await notifications.refresh()
        // Without permission nothing is recorded, so the alert still comes once it is granted.
        guard alertsAreActive else { return }
        defaults.set(Date(), forKey: Preferences.lastAlert)
        await refreshStaleScan()
        await measureSizes()
        await notifications.post("low-space", title: t("Disk alanı azalıyor", "Disk space is running low"),
                                 body: Self.alertBody(free: space.free, found: foundBytes, growth: growth))
    }

    nonisolated static func alertBody(free: Int64, found: Int64, growth: GrowthReport?) -> String {
        let body = t("\(formatBytes(free)) boş alan kaldı, \(formatBytes(found)) temizlenebilir.",
                     "\(formatBytes(free)) left. \(formatBytes(found)) can be cleared.")
        guard let growth, let top = growth.folders.first else { return body }
        return body + " " + t("Son \(growth.days) günde en çok büyüyen: \(top.name), +\(formatBytes(top.grown)).",
                              "Grew most in \(growth.days) days: \(top.name), +\(formatBytes(top.grown)).")
    }

    // MARK: Growth

    private func recordSizesIfDue() async {
        guard !showsSampleData, phase == .ready, GrowthLog.standard.isDue() else { return }
        await measureSizes()
    }

    @discardableResult
    private func measureSizes() async -> SizeRecord {
        let (home, folders, moves) = (home, projectFolders, folderMoves)
        let (record, report) = await Task.detached(priority: .utility) {
            let record = GrowthLog.measure(home: home, projectFolders: folders)
            return (record, GrowthLog.standard.add(record))
        }.value
        if moves == folderMoves { growth = report }
        return record
    }

    func turnOnAlerts() async {
        wantsAlerts = true
        NSApp.activate()
        if notifications.permission == .denied { Notifications.openSystemSettings(); return }
        guard await notifications.request() else { return }
        let threshold = UserDefaults.standard.integer(forKey: Preferences.thresholdGB)
        await notifications.post("enabled", title: t("Bildirimler açık", "Notifications are on"),
                                 body: t("Boş alan \(threshold) GB'ın altına inince haber vereceğim.",
                                         "You will hear from Gust when free space drops below \(threshold) GB."))
    }

    func popoverOpened() {
        guard !showsSampleData else { return }
        space = DiskSpace.current()
        Task { await notifications.refresh() }
        guard phase == .ready, !isScanning else { return }
        if Date().timeIntervalSince(lastScan) > 60 { scan() } else { Task { await refreshBlockers() } }
    }

    /// An open confirmation or result would otherwise hold up the weekly clean and the daily sizes.
    func popoverVisibilityChanged(_ visible: Bool) {
        isPopoverOpen = visible
        if !visible, !isSweeping { phase = .ready }
    }

    // MARK: Scanning

    func scan() {
        guard !isSweeping, !showsSampleData else { return }
        generation += 1
        isScanning = true
        let current = generation
        let scanner = Scanner(home: home, projectFolders: projectFolders,
                              dormantDays: dormantDays, toolPaths: toolPaths)
        scanTask = Task {
            // What is in use changes faster than sizes do.
            await refreshBlockers()
            var seen = Set<String>()
            for await event in scanner.events() {
                guard current == generation else { return }
                switch event {
                case .toolPaths(let paths): toolPaths = paths
                case .item(let item) where hidden[item.id] == nil:
                    seen.insert(item.id)
                    show(item)
                case .item: break
                }
            }
            guard current == generation else { return }
            items.removeAll { !seen.contains($0.id) }
            selection.formIntersection(seen)
            isScanning = false
            lastScan = Date()
            space = DiskSpace.current()
            save()
        }
    }

    /// Scans if the last results are old, and waits for a scan that is running.
    private func refreshStaleScan() async {
        if phase == .ready, !isScanning, Date().timeIntervalSince(lastScan) > 600 { scan() }
        while isScanning, let scanTask { await scanTask.value }
    }

    private func show(_ item: CleanupItem) {
        if let index = items.firstIndex(where: { $0.id == item.id }) {
            items[index] = item
        } else {
            items.append(item)
            // Nothing is added to a selection the user is being asked to confirm.
            if item.selectedByDefault, !deselected.contains(item.id), phase != .confirming { selection.insert(item.id) }
        }
        items.sort { $0.bytes > $1.bytes }
    }

    private func refreshBlockers() async {
        let running = await Task.detached { RunningThings.current() }.value
        for index in items.indices { items[index].blockedBy = running.blocker(for: items[index]) }
    }

    /// The running app that blocks the item, if it can be asked to quit.
    func blockingApp(of item: CleanupItem) -> NSRunningApplication? {
        guard let app = item.blockingApps.first(where: { $0.name == item.blockedBy }) else { return nil }
        return NSRunningApplication.runningApplications(withBundleIdentifier: app.bundleID).first
    }

    /// Asks the app to quit the normal way, so it can still prompt for unsaved work.
    func quit(_ app: NSRunningApplication) {
        app.terminate()
        Task {
            for _ in 0..<10 where !app.isTerminated { try? await Task.sleep(for: .seconds(1)) }
            await refreshBlockers()
        }
    }

    func hide(_ item: CleanupItem) {
        hidden[item.id] = item.title
        items.removeAll { $0.id == item.id }
        selection.remove(item.id)
    }

    func unhide(_ id: String) {
        hidden[id] = nil
        scan()
    }

    func setSelected(_ on: Bool, _ ids: [String]) {
        if on {
            deselected.subtract(ids)
            selection.formUnion(ids)
        } else {
            deselected.formUnion(ids)
            selection.subtract(ids)
        }
    }

    // MARK: Cleaning

    func sweep() {
        let targets = selectedItems
        guard phase == .confirming, !isTrashing, let first = targets.first else { return }
        phase = .sweeping(done: 0, total: targets.count, title: first.title)
        Task {
            let before = Reclaim.freeBytes()
            let total = await Reclaim.check(await clean(targets), before: before)
            record(total.freed, automatic: false)
            phase = isPopoverOpen ? .finished(total) : .ready
            space = DiskSpace.current()
            await rescanAfterCleaning(targets)
        }
    }

    private func clean(_ targets: [CleanupItem]) async -> CleanupOutcome {
        generation += 1
        isScanning = false
        let cleaner = Cleaner(pathGuard: PathGuard(home: home, extraRoots: [Catalog.claudeScratch]), dormantDays: dormantDays)
        var total = CleanupOutcome()
        for (index, item) in targets.enumerated() {
            phase = .sweeping(done: index, total: targets.count, title: item.title)
            // Checked per item, because an app may have been opened since the scan.
            let outcome = await Task.detached { cleaner.clean(item, running: .current()) }.value
            total.freed += outcome.freed
            total.skipped += outcome.skipped
        }
        return total
    }

    /// The scan brings back whatever could not be deleted.
    private func rescanAfterCleaning(_ targets: [CleanupItem]) async {
        let cleaned = Set(targets.map(\.id))
        items.removeAll { cleaned.contains($0.id) }
        scan()
    }

    private func record(_ freed: Int64, automatic: Bool) {
        guard freed > 0 else { return }
        history = Array(([CleanRecord(date: Date(), bytes: freed, automatic: automatic)] + history).prefix(200))
    }

    static func autoCleanIsDue(last: Date?, now: Date = Date()) -> Bool {
        last.map { now.timeIntervalSince($0) >= 7 * 86_400 } ?? false
    }

    private func autoCleanIfDue() async {
        let defaults = UserDefaults.standard
        guard defaults.bool(forKey: Preferences.autoClean), phase == .ready, !isScanning, !isTrashing,
              Self.autoCleanIsDue(last: defaults.object(forKey: Preferences.lastAutoClean) as? Date) else { return }
        await refreshStaleScan()
        // The scan takes a while, and the user may have opened Gust or turned this off meanwhile.
        guard defaults.bool(forKey: Preferences.autoClean), phase == .ready, !isScanning, !isTrashing else { return }
        defaults.set(Date(), forKey: Preferences.lastAutoClean)
        let targets = selectedItems.filter(\.isAutoCleanable)
        guard !targets.isEmpty else { return }
        let outcome = await clean(targets)
        record(outcome.freed, automatic: true)
        phase = .ready
        await rescanAfterCleaning(targets)
        if alertsAreActive, outcome.freed > 0 {
            await notifications.post("auto-clean", title: t("\(formatBytes(outcome.freed)) temizlendi", "\(formatBytes(outcome.freed)) cleared"),
                                     body: t("Haftalık otomatik temizlik bitti.", "The weekly automatic clean is done."))
        }
    }

    // MARK: Folders

    func addProjectFolder() {
        guard !isTrashing else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.message = t("Projelerinin durduğu klasörü seç.", "Choose the folder that holds your projects.")
        NSApp.activate()
        guard panel.runModal() == .OK else { return }
        projectFolders += panel.urls.map(\.path).filter { !projectFolders.contains($0) }
        scan()
    }

    func scanBigFolders(preserveSelection: Bool = false) async {
        guard !showsSampleData, !isTrashing else { return }
        folderScan += 1
        let current = folderScan
        let previous = preserveSelection ? selectedFolders : []
        bigFolders = nil
        selectedFolders = []
        trashableFolders = []
        trashOutcome = nil
        let (home, known, folders, toolPaths) = (home, items, projectFolders, toolPaths)
        let restored = trashedFolders.restored
        let measured = await measureSizes().sizes
        // The window may have been closed and opened again, which starts a newer scan.
        guard current == folderScan else { return }
        let candidates = Array(measured.keys)
        let (found, trashable) = await Task.detached {
            let sizes = measured.filter { path, _ in !folders.contains { PathGuard.isInside(path, $0) } }
            // The list on screen leaves out hidden items, so the catalog is read too.
            let cleanable = Catalog(home: home, tools: toolPaths).items() + known
            let trash = FolderTrash(pathGuard: PathGuard(home: home), projectFolders: folders, cleanable: cleanable)
            return (BigFolderScanner(home: home).folders(in: sizes, cleanable: known.isEmpty ? cleanable : known),
                    Set(candidates.filter { trash.approve($0) != nil }))
        }.value
        guard current == folderScan else { return }
        trashedFolders.didScan(restored)
        folderSizes = measured
        trashableFolders = trashable
        selectedFolders = previous.intersection(trashable)
        bigFolders = found
    }

    /// Full size of the ticked folders. The list of big folders leaves out what the sweep list covers.
    var selectedFolderBytes: Int64 { selectedFolders.reduce(0) { $0 + (folderSizes[$1] ?? 0) } }

    func trashSelectedFolders() {
        let paths = selectedFolders.intersection(trashableFolders).sorted()
        guard !paths.isEmpty, !isTrashing, !isSweeping, !showsSampleData else { return }
        isTrashing = true
        trashOutcome = nil
        folderMoves += 1
        let (home, known, folders, toolPaths) = (home, items, projectFolders, toolPaths)
        Task {
            // Everything is checked again: apps, project folders and symlinks may have changed since the scan.
            let outcome = await Task.detached {
                FolderTrash(pathGuard: PathGuard(home: home), projectFolders: folders,
                            cleanable: Catalog(home: home, tools: toolPaths).items() + known).move(paths)
            }.value
            let moved = Set(outcome.moved)
            trashedFolders.record(moved)
            bigFolders?.removeAll { moved.contains($0.path) }
            growth = growth.map { GrowthReport(days: $0.days, folders: $0.folders.filter { !moved.contains($0.path) }) }
            trashableFolders.subtract(moved)
            selectedFolders.subtract(moved)
            trashOutcome = outcome
            folderMoves += 1
            isTrashing = false
            space = DiskSpace.current()
            if !moved.isEmpty { scan() }
        }
    }
}

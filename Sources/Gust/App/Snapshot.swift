#if DEBUG
import SwiftUI

/// Renders the main views with sample data, so the UI can be checked without clicking through it.
@MainActor
enum Snapshot {
    static func write(to folder: String) async {
        let model = AppModel()
        model.showsSampleData = true
        model.space = DiskSpace(free: 41_200_000_000, total: 494_000_000_000)
        func sample(_ id: String, _ category: CleanupCategory, _ title: String, _ detail: String, _ bytes: Int64,
                    _ blocker: String? = nil) -> CleanupItem {
            CleanupItem(id: id, category: category, title: title, detail: detail, roots: [], bytes: bytes, blockedBy: blocker)
        }
        let refetch = t("Gerektiğinde yeniden indirilir.", "Downloaded again when needed.")
        model.items = [
            sample("a", .xcode, "DerivedData", t("Derleme çıktıları ve indeksler. Sonraki derlemede yeniden oluşur.", "Build output and indexes. Rebuilt on your next build."), 18_400_000_000),
            sample("b", .xcode, "Swift Package Manager", refetch, 1_200_000_000, "Xcode"),
            sample("c", .javascript, "npm", refetch, 3_900_000_000),
            sample("d", .python, "uv", refetch, 2_100_000_000),
            sample("e", .projects, "eski-proje", t("Son değişiklik: 3 ay önce. Silinecek: node_modules", "Last changed 3 months ago. Removes node_modules"), 840_000_000),
        ]
        model.items.insert(sample("r", .xcode, "iOS 27.2 (24B8117)", refetch, 8_300_000_000), at: 1)
        var kept = sample("w", .worktrees, "gust · brave-fox", refetch, 1_900_000_000)
        kept.keepReason = t("commit edilmemiş değişiklik var", "it has uncommitted changes")
        model.items.append(kept)
        model.selection = ["a", "c"]
        let phases: [(String, AppModel.Phase)] = [
            ("ready", .ready), ("confirming", .confirming), ("finished", .finished(CleanupOutcome(freed: 22_300_000_000, skipped: 1, gained: 4_100_000_000, snapshots: 2))),
        ]
        for (name, phase) in phases {
            model.phase = phase
            await save(PopoverView(windows: WindowPresenter(model: model)).environment(model), to: "\(folder)/\(name).png")
        }
        model.phase = .ready
        await save(PopoverView(windows: WindowPresenter(model: model)).environment(model), to: "\(folder)/light.png", dark: false)
        model.phase = .confirming
        model.selection = ["r"]
        await save(PopoverView(windows: WindowPresenter(model: model)).environment(model), to: "\(folder)/download.png", dark: false)
        model.growth = GrowthReport(days: 7, folders: [FolderGrowth(path: NSHomeDirectory() + "/Library/Application Support/Sample", grown: 12_400_000_000, bytes: 100_000_000_000)])
        model.bigFolders = [BigFolder(path: NSHomeDirectory() + "/Library/Application Support/Sample", bytes: 100_000_000_000, hint: nil)]
        model.trashableFolders = [NSHomeDirectory() + "/Library/Application Support/Sample"]
        model.selectedFolders = model.trashableFolders
        model.folderSizes = [NSHomeDirectory() + "/Library/Application Support/Sample": 100_000_000_000]
        await save(BigFoldersView().frame(width: 560, height: 480).environment(model), to: "\(folder)/folders.png", dark: false)
        await save(WelcomeView {}.environment(model), to: "\(folder)/welcome.png")
        await save(SettingsView().environment(model), to: "\(folder)/settings.png")
    }

    private static func save(_ view: some View, to path: String, dark: Bool = true) async {
        let host = NSHostingView(rootView: view.background(Color(nsColor: .windowBackgroundColor)).environment(\.colorScheme, dark ? .dark : .light))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize), styleMask: .borderless, backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        try? await Task.sleep(for: .milliseconds(300))
        guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        host.cacheDisplay(in: host.bounds, to: bitmap)
        try? bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
}
#endif

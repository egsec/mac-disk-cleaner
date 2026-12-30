import Foundation

struct BigFolder: Identifiable, Equatable, Sendable {
    let path: String
    let bytes: Int64
    let hint: String?
    var id: String { path }
}

/// Lists large folders that Gust does not clean. `FolderTrash` moves the ones the user picks to the Trash.
struct BigFolderScanner: Sendable {
    let home: String
    var minimum: Int64 = 100_000_000

    /// Containers and Group Containers are left out: reading them makes macOS ask for permission app by app.
    private static let parents = ["Library/Application Support", "Library/Caches", "Library/Developer/Xcode",
                                  "Library/Developer/CoreSimulator", ".cache", ".local/share"]
    private static let single = ["Library/Logs", "Library/Android", "Library/pnpm"]

    func scan(cleanable: [CleanupItem]) -> [BigFolder] { folders(in: sizes(), cleanable: cleanable) }

    /// Size of every folder this scanner looks at.
    func sizes() -> [String: Int64] {
        var folders = Self.parents.flatMap { Disk.children(home + "/" + $0) }
        folders += Disk.children(home + "/.local")
        folders += Self.single.map { home + "/" + $0 }
        folders += Disk.children(home).filter { ($0 as NSString).lastPathComponent.hasPrefix(".") }
        let skipped = Set((Self.parents + [".Trash", ".local"]).map { home + "/" + $0 })
        var sizes: [String: Int64] = [:]
        for path in folders where !Task.isCancelled && !skipped.contains(path) && Disk.isDirectory(path)
            && !(path as NSString).lastPathComponent.hasPrefix("com.apple.") {
            sizes[path] = Disk.measure(path).bytes
        }
        return sizes
    }

    func folders(in sizes: [String: Int64], cleanable: [CleanupItem]) -> [BigFolder] {
        let covered = cleanable.flatMap(\.roots)
        return sizes.compactMap { path, size in
            guard size >= minimum, !covered.contains(path) else { return nil }
            // Whatever the sweep list already covers is not repeated here.
            let inside = covered.filter { PathGuard.isInside($0, path) }.reduce(Int64(0)) { $0 + Disk.measure($1).bytes }
            let bytes = size - inside
            return bytes >= minimum ? BigFolder(path: path, bytes: bytes, hint: hint(path)) : nil
        }.sorted { $0.bytes > $1.bytes }
    }

    private func hint(_ path: String) -> String? {
        switch path.dropFirst(home.count + 1) {
        case "Library/Developer/Xcode/Archives":
            t("Yayınladığın sürümlerin sembolleri. Emin değilsen tut.", "Debug symbols of builds you shipped. Keep them unless you are sure.")
        case "Library/Developer/CoreSimulator/Devices":
            t("Simülatör cihazları. Verileri süpürme listesinden silinebilir.", "Simulator devices. Their data can be erased from the sweep list.")
        case "Library/Application Support/MobileSync":
            t("iPhone ve iPad yedekleri. Finder'daki cihaz ayarlarından sil.", "iPhone and iPad backups. Delete them in Finder, in the device's settings.")
        case ".cache/huggingface", ".ollama", ".lmstudio":
            t("AI modellerinin klasörü. Modeller ana listede tek tek durur.", "Folder of AI models. The main list shows each model.")
        case ".claude", ".codex", ".gemini", ".cursor":
            t("AI aracının ayarları ve oturum geçmişi. Gust dokunmaz.", "Settings and session history of an AI tool. Gust does not touch it.")
        case "Library/Android":
            t("Android SDK. Android Studio SDK Manager'dan yönet.", "The Android SDK. Manage it in Android Studio's SDK Manager.")
        case ".android":
            t("Android emülatörleri. Device Manager'dan sil.", "Android emulators. Delete them in Device Manager.")
        case ".docker":
            t("Docker ayarları ve araçları. İmajlar, Docker açıkken ana listede durur.", "Docker settings and tools. Images are in the main list while Docker is running.")
        default: nil
        }
    }
}

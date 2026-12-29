import Foundation

/// Compares what was deleted with the space the disk really gained.
enum Reclaim {
    /// Free bytes without purgeable space. The figure in the menu bar includes purgeable space, so
    /// it would hide files that a snapshot still holds.
    static func freeBytes() -> Int64? { volume().map { Int64($0.f_bavail) * Int64($0.f_bsize) } }

    private static func volume() -> statfs? {
        var info = statfs()
        return statfs(NSHomeDirectory(), &info) == 0 ? info : nil
    }

    /// Local snapshots of the volume that holds the home folder.
    static func snapshotCount() -> Int {
        guard var info = volume() else { return 0 }
        let mount = withUnsafeBytes(of: &info.f_mntonname) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        guard let r = Shell.run("/usr/sbin/diskutil", ["apfs", "listSnapshots", "-plist", mount], timeout: 15), r.status == 0 else { return 0 }
        return parseSnapshots(r.output)
    }

    static func parseSnapshots(_ plist: String) -> Int {
        let root = try? PropertyListSerialization.propertyList(from: Data(plist.utf8), format: nil) as? [String: Any]
        return (root?["Snapshots"] as? [Any])?.count ?? 0
    }

    /// APFS returns space with a delay, so this waits a few seconds for the figure to catch up.
    static func check(_ outcome: CleanupOutcome, before: Int64?) async -> CleanupOutcome {
        guard outcome.freed > 0, let before else { return outcome }
        var result = outcome
        for attempt in 0..<6 {
            if attempt > 0 { try? await Task.sleep(for: .seconds(1)) }
            result.gained = freeBytes().map { max(0, $0 - before) }
            if !result.isShort { return result }
        }
        result.snapshots = await Task.detached { snapshotCount() }.value
        return result
    }
}

extension CleanupOutcome {
    /// Other programs write to the disk meanwhile, so small differences do not count.
    var isShort: Bool { gained.map { freed - $0 > max(freed / 5, 100_000_000) } ?? false }

    var explanation: String {
        guard let gained else { return t("Boş alanın güncellenmesi biraz sürebilir.", "Free space can take a moment to update.") }
        guard isShort else { return t("Boş alan \(formatBytes(gained)) arttı.", "Free space grew by \(formatBytes(gained)).") }
        let growth = t("Boş alan şimdilik \(formatBytes(gained)) arttı.", "Free space grew by \(formatBytes(gained)) so far.")
        if snapshots > 0 {
            return growth + " " + t("Kalanı büyük olasılıkla \(snapshots) yerel APFS snapshot'ında duruyor. Snapshot silinince açılır; Time Machine kendininkileri genelde 24 saat sonra siler.",
                                    "The rest is probably held by \(snapshots) local APFS snapshots. It is freed when they are deleted; Time Machine usually deletes its own after 24 hours.")
        }
        return growth + " " + t("Snapshot yok. macOS veya Docker kalanı birkaç dakika içinde bırakabilir.",
                                "There are no snapshots. macOS or Docker may release the rest within a few minutes.")
    }
}

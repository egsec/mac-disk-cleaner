import Foundation

struct DiskSpace: Equatable, Sendable {
    var free: Int64
    var total: Int64
    var volumeName = "Macintosh HD"

    static func current() -> DiskSpace? {
        let keys: Set<URLResourceKey> = [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey, .volumeLocalizedNameKey]
        // A new URL each time, because URL caches resource values.
        guard let v = try? URL(fileURLWithPath: NSHomeDirectory()).resourceValues(forKeys: keys),
              let free = v.volumeAvailableCapacityForImportantUsage, let total = v.volumeTotalCapacity else { return nil }
        return DiskSpace(free: free, total: Int64(total), volumeName: v.volumeLocalizedName ?? "Macintosh HD")
    }
}

struct FolderMeasure: Equatable, Sendable {
    var bytes: Int64 = 0
    var newest: Date = .distantPast
}

enum Disk {
    /// Allocated size and newest file date below a path. Does not follow symlinks or cross
    /// volumes. A hard-linked file counts once, and only if all its links are below the path.
    /// - Parameter skip: folder names that are left out.
    static func measure(_ path: String, skip: Set<String> = []) -> FolderMeasure {
        var info = stat()
        guard lstat(path, &info) == 0 else { return FolderMeasure() }
        guard info.st_mode & S_IFMT == S_IFDIR else {
            return FolderMeasure(bytes: Int64(info.st_blocks) * 512,
                                 newest: Date(timeIntervalSince1970: TimeInterval(info.st_mtimespec.tv_sec)))
        }
        return FolderWalk(path, skip: skip).run()
    }

    static func children(_ path: String) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []).sorted().map { path + "/" + $0 }
    }

    static func isDirectory(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
    }
}

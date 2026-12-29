import Foundation

/// Folder sizes at one moment.
struct SizeRecord: Codable, Equatable, Sendable {
    var date: Date
    var sizes: [String: Int64]
    /// Project folders that were measured too.
    var projectFolders: [String] = []
}

struct FolderGrowth: Identifiable, Equatable, Sendable {
    let path: String
    let grown: Int64
    let bytes: Int64
    var id: String { path }
    var grownID: String { "grown:" + path }
    var name: String { (path as NSString).lastPathComponent }
}

struct GrowthReport: Equatable, Sendable {
    let days: Int
    let folders: [FolderGrowth]
}

/// Keeps one record of folder sizes per day and tells which folders grew.
struct GrowthLog: Sendable {
    let file: URL
    static let recordEvery: TimeInterval = 20 * 3600
    static let keepDays = 15.0
    static let minimumGrowth: Int64 = 50_000_000
    /// Smaller folders are not stored. A folder that is missing from a record was below this.
    static let minimumSize: Int64 = 10_000_000

    static let standard = GrowthLog(file: URL.applicationSupportDirectory.appending(path: "Gust/sizes.json"))

    func records() -> [SizeRecord] {
        ((try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([SizeRecord].self, from: $0) } ?? []).sorted { $0.date < $1.date }
    }

    func isDue(now: Date = Date()) -> Bool {
        records().last.map { now.timeIntervalSince($0.date) >= Self.recordEvery } ?? true
    }

    static func measure(home: String, projectFolders: [String]) -> SizeRecord {
        var sizes = BigFolderScanner(home: home).sizes()
        for folder in projectFolders.flatMap(Disk.children) where Disk.isDirectory(folder) && sizes[folder] == nil {
            sizes[folder] = Disk.measure(folder).bytes
        }
        return SizeRecord(date: Date(), sizes: sizes, projectFolders: projectFolders)
    }

    /// Compares with the past, then stores the record if the last one is old enough.
    func add(_ record: SizeRecord) -> GrowthReport? {
        let past = records()
        let report = Self.report(record, past: past)
        if past.last.map({ record.date.timeIntervalSince($0.date) >= Self.recordEvery }) ?? true {
            var stored = record
            stored.sizes = record.sizes.filter { $0.value >= Self.minimumSize }
            let kept = past.filter { record.date.timeIntervalSince($0.date) < Self.keepDays * 86_400 } + [stored]
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? JSONEncoder().encode(kept).write(to: file, options: .atomic)
        }
        return report
    }

    /// Compares with the record from a week ago, or the oldest one if tracking started later.
    /// Returns nil while there is nothing old enough to compare with.
    static func report(_ current: SizeRecord, past: [SizeRecord]) -> GrowthReport? {
        func age(_ record: SizeRecord) -> TimeInterval { current.date.timeIntervalSince(record.date) }
        let usable = past.filter { age($0) >= recordEvery }.sorted { $0.date < $1.date }
        guard let base = usable.last(where: { age($0) >= 6.5 * 86_400 }) ?? usable.first else { return nil }
        let folders = current.sizes.compactMap { path, bytes -> FolderGrowth? in
            // A project folder added since then is not growth.
            if base.sizes[path] == nil,
               current.projectFolders.contains(where: { PathGuard.isInside(path, $0) && !base.projectFolders.contains($0) }) { return nil }
            let grown = bytes - (base.sizes[path] ?? 0)
            return grown >= minimumGrowth ? FolderGrowth(path: path, grown: grown, bytes: bytes) : nil
        }
        return GrowthReport(days: max(1, Int((age(base) / 86_400).rounded())), folders: folders.sorted { $0.grown > $1.grown })
    }
}

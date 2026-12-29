import Foundation

enum Simulators {
    struct Device: Decodable, Sendable {
        let udid: String
        let state: String
        let isAvailable: Bool?
        let dataPath: String?
    }
    private struct Listing: Decodable { let devices: [String: [Device]] }

    static func devices() -> [Device] { devicesByRuntime()?.values.flatMap { $0 } ?? [] }

    static func parse(_ json: String) -> [Device] {
        parseDevices(json)?.values.flatMap { $0 } ?? []
    }

    private static func parseDevices(_ json: String) -> [String: [Device]]? {
        (try? JSONDecoder().decode(Listing.self, from: Data(json.utf8)))?.devices
    }

    // MARK: Runtimes

    struct Runtime: Decodable, Equatable, Sendable {
        let identifier: String
        let version: String?
        let build: String?
        let deletable: Bool?
        let sizeBytes: Int64?
        let state: String?
        let platformIdentifier: String?
        let runtimeIdentifier: String?
        let path: String?

        /// simctl gives the same runtime a new identifier now and then, and can list it twice. The path stays.
        var key: String { path ?? identifier }

        var title: String {
            let platform = switch platformIdentifier {
            case "com.apple.platform.iphonesimulator": "iOS"
            case "com.apple.platform.watchsimulator": "watchOS"
            case "com.apple.platform.appletvsimulator": "tvOS"
            case "com.apple.platform.xrsimulator": "visionOS"
            default: t("Simülatör", "Simulator")
            }
            return [platform, version, device.map { "· " + $0 }, build.map { "(\($0))" }].compactMap { $0 }.joined(separator: " ")
        }

        /// Some runtimes serve a single device: "…SimRuntime.iOS-27-2-iPhone19-4". They are not duplicates of the general one.
        var device: String? {
            guard let last = runtimeIdentifier?.split(separator: ".").last,
                  let match = last.firstMatch(of: /^[A-Za-z]+(?:-[0-9]+)+-([A-Za-z].*)$/) else { return nil }
            return String(match.1).replacing(/-([0-9]+)$/) { "," + $0.1 }
        }
    }

    /// Returns nil if the list could not be read, which is not the same as having no runtimes.
    static func runtimes(simctl: String? = DeveloperTools.simctl) -> [Runtime]? {
        guard let simctl, let r = Shell.run(simctl, ["runtime", "list", "-j"], timeout: 30), r.status == 0 else { return nil }
        return parseRuntimes(r.output)
    }

    static func parseRuntimes(_ json: String) -> [Runtime]? {
        (try? JSONDecoder().decode([String: Runtime].self, from: Data(json.utf8)))?.values.sorted { $0.identifier < $1.identifier }
    }

    static let unusedDays = 30

    static func runtimeItems() -> [CleanupItem] {
        guard let all = runtimes(), !all.isEmpty else { return [] }
        let outdated = matches(["--outdated"])
        let unused = matches(["--notUsedSinceDays", String(unusedDays)])
        let devices = devicesByRuntime() ?? [:]
        return Dictionary(grouping: all.filter { $0.deletable != false }, by: \.key).map { key, entries in
            let runtime = entries.first { $0.state == "Ready" } ?? entries[0]
            let identifiers = Set(entries.map(\.identifier))
            var notes: [String] = []
            if let device = runtime.device { notes.append(t("Yalnızca \(device) için.", "Only for \(device).")) }
            if !outdated.isDisjoint(with: identifiers) { notes.append(t("Daha yeni sürümü yüklü.", "A newer version is installed.")) }
            if !unused.isDisjoint(with: identifiers) {
                notes.append(t("\(unusedDays) gündür kullanılmadı.", "Not used for \(unusedDays) days."))
            }
            let count = runtime.runtimeIdentifier.flatMap { devices[$0]?.count } ?? 0
            if count > 0 { notes.append(t("\(count) simülatör kullanılamaz olur.", "\(count) simulators stop working.")) }
            notes.append(t("Xcode ayarlarındaki Components bölümünden yeniden indirilir.", "Download it again under Components in Xcode's settings."))
            return CleanupItem(
                id: "runtime:" + key, category: .xcode, title: runtime.title, detail: notes.joined(separator: " "),
                roots: [], action: .deleteRuntime(key: key),
                blockingApps: [BlockingApp(name: "Simulator", bundleID: "com.apple.iphonesimulator"),
                               BlockingApp(name: "Xcode", bundleID: "com.apple.dt.Xcode")],
                blockingProcesses: ["xcodebuild"], selectedByDefault: false, bytes: runtime.sizeBytes ?? 0)
        }
    }

    /// Identifiers simctl would delete for a filter. Older versions may not know --dry-run, and
    /// a scan must never delete, so the filter only runs if the help text lists the option.
    private static func matches(_ filter: [String]) -> Set<String> {
        guard let simctl = DeveloperTools.simctl, runtimeHelp.contains("--dry-run"), runtimeHelp.contains(filter[0]),
              let r = Shell.run(simctl, ["runtime", "delete", "--dry-run"] + filter, includesErrors: true, timeout: 30), r.status == 0 else { return [] }
        return identifiers(in: r.output)
    }

    static func identifiers(in output: String) -> Set<String> {
        Set(output.matches(of: /[0-9A-Fa-f]{8}(?:-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}/).map { $0.output.uppercased() })
    }

    /// simctl prints its help to stderr.
    private static let runtimeHelp = DeveloperTools.simctl.flatMap {
        Shell.run($0, ["help", "runtime"], includesErrors: true, timeout: 10)?.output
    } ?? ""

    /// Returns nil if the list could not be read.
    private static func devicesByRuntime(simctl: String? = DeveloperTools.simctl) -> [String: [Device]]? {
        guard let simctl, let r = Shell.run(simctl, ["list", "devices", "-j"], timeout: 30), r.status == 0 else { return nil }
        return parseDevices(r.output)
    }

    /// Some runtimes report success and stay, or hang in "Deleting". One counts as deleted only when
    /// neither the list nor the disk has it any more.
    static func deleteRuntime(_ key: String, simctl: String? = DeveloperTools.simctl, attempts: Int = 30,
                              interval: TimeInterval = 2) -> CleanupOutcome {
        func entries() -> [Runtime]? { runtimes(simctl: simctl)?.filter { $0.key == key } }
        guard let simctl, let found = entries(), let runtime = found.first,
              // simctl would shut running simulators down first.
              let devices = devicesByRuntime(simctl: simctl)?.values.flatMap({ $0 }),
              !devices.contains(where: { $0.state != "Shutdown" && $0.isAvailable != false }) else { return CleanupOutcome(skipped: 1) }
        for entry in found { _ = Shell.run(simctl, ["runtime", "delete", entry.identifier], timeout: 300) }
        for _ in 0..<attempts {
            if entries()?.isEmpty == true, !FileManager.default.fileExists(atPath: key) {
                return CleanupOutcome(freed: runtime.sizeBytes ?? 0)
            }
            Thread.sleep(forTimeInterval: interval)
        }
        return CleanupOutcome(skipped: 1)
    }

    // MARK: Devices

    static func bytes(for action: CleanupAction) -> Int64 {
        // Each simulator counts for one of the two items only.
        let unavailable = action == .deleteUnavailableSimulators
        return devices().filter { ($0.isAvailable == false) == unavailable }
            .compactMap(\.dataPath).reduce(0) { $0 + Disk.measure($1).bytes }
    }

    static func perform(_ action: CleanupAction) -> Bool {
        guard let simctl = DeveloperTools.simctl else { return false }
        if action == .eraseSimulators, devices().contains(where: { $0.state != "Shutdown" && $0.isAvailable != false }) { return false }
        let arguments = action == .eraseSimulators ? ["erase", "all"] : ["delete", "unavailable"]
        return Shell.run(simctl, arguments, timeout: 300)?.status == 0
    }
}

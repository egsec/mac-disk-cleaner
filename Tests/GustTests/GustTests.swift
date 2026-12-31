import Foundation
import Testing
@testable import Gust

/// A throwaway home folder. No test touches the real one.
final class TemporaryHome {
    let path: String
    init() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("gust-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        path = PathGuard.canonical(url.path)!
    }
    deinit { try? FileManager.default.removeItem(atPath: path) }

    @discardableResult
    func file(_ relative: String, bytes: Int = 5_000, daysOld: Double = 0) throws -> String {
        let url = URL(fileURLWithPath: path + "/" + relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 1, count: bytes).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -daysOld * 86_400)], ofItemAtPath: url.path)
        return url.path
    }
    func exists(_ relative: String) -> Bool { FileManager.default.fileExists(atPath: path + "/" + relative) }
    var cleaner: Cleaner { Cleaner(pathGuard: PathGuard(home: path)) }
}

private let idle = RunningThings(commandLines: ["/sbin/launchd"])

private func cacheItem(_ roots: [String], action: CleanupAction = .emptyRoots) -> CleanupItem {
    CleanupItem(id: "x", category: .other, title: "x", detail: "", roots: roots, action: action)
}

@Suite struct PathGuardTests {
    @Test func acceptsCachesAndRefusesEverythingImportant() throws {
        let home = try TemporaryHome()
        for f in ["Library/Caches/pip/a", "Library/Keychains/a", ".ssh/id", "Documents/a/b", ".claude/x", "Library/Preferences/p"] { try home.file(f) }
        let pathGuard = PathGuard(home: home.path)
        try pathGuard.checkCache(home.path + "/Library/Caches/pip")
        for bad in ["", "/Library", "/Library/Caches", "/library/keychains", "/Library/Keychains/a", "/.ssh", "/.ssh/id",
                    "/Documents", "/Documents/a", "/.claude", "/.claude/x", "/Library/Preferences/p", "/Library/Caches/../Keychains"] {
            #expect(throws: PathGuard.Refusal.self, "\(bad)") { try pathGuard.checkCache(home.path + bad) }
        }
        for outside in ["/", "/usr", "/Applications", "relative/path"] {
            #expect(throws: PathGuard.Refusal.self, "\(outside)") { try pathGuard.checkCache(outside) }
        }
    }

    @Test func refusesSymlinksToOtherPlaces() throws {
        let home = try TemporaryHome()
        try home.file("Documents/work/thesis.txt")
        try home.file("Library/Caches/keep")
        let fm = FileManager.default
        try fm.createSymbolicLink(atPath: home.path + "/Library/Caches/pip", withDestinationPath: home.path + "/Documents/work")
        try fm.createSymbolicLink(atPath: home.path + "/.cache", withDestinationPath: home.path + "/Documents")
        let outcome = home.cleaner.clean(cacheItem([home.path + "/Library/Caches/pip", home.path + "/.cache/work"]), running: idle)
        #expect(outcome.skipped == 2)
        #expect(home.exists("Documents/work/thesis.txt"))
    }
}

@Test func guardIgnoresAnExtraRootThatIsALink() throws {
    let home = try TemporaryHome()
    let other = try TemporaryHome()
    try home.file("Documents/thesis.txt")
    try other.file("real/a")
    try FileManager.default.createSymbolicLink(atPath: other.path + "/scratch", withDestinationPath: home.path + "/Documents")
    let pathGuard = PathGuard(home: home.path, extraRoots: [other.path + "/scratch", other.path + "/real"])
    #expect(throws: PathGuard.Refusal.self) { try pathGuard.checkCache(home.path + "/Documents/thesis.txt") }
    try pathGuard.checkCache(other.path + "/real/a")
}

/// Deleting one of two links frees nothing.
@Test func filesLinkedFromElsewhereDoNotCount() throws {
    let home = try TemporaryHome()
    let file = try home.file("store/blob", bytes: 900_000)
    try home.file("project/a")
    #expect(Disk.measure(home.path + "/store").bytes >= 900_000)
    try FileManager.default.linkItem(atPath: file, toPath: home.path + "/project/blob")
    #expect(Disk.measure(home.path + "/store").bytes < 900_000)
    #expect(Disk.measure(home.path).bytes >= 900_000)
}

/// Compares the parallel walk with du on a tree big enough to use several threads.
@Test func folderSizesMatchDu() throws {
    let home = try TemporaryHome()
    for folder in 0..<60 { for f in 0..<5 { try home.file("tree/\(folder)/sub/\(f)", bytes: 3_000 + folder * 700, daysOld: 5) } }
    let newest = try home.file("tree/7/sub/new", daysOld: 1)
    try FileManager.default.linkItem(atPath: newest, toPath: home.path + "/tree/9/hardlink")
    try FileManager.default.createSymbolicLink(atPath: home.path + "/tree/link", withDestinationPath: "/usr")
    try home.file("tree/skipped/big", bytes: 900_000)
    try home.file("tree/.DS_Store")
    let du = try #require(Shell.run("/usr/bin/du", ["-sk", home.path + "/tree"], timeout: 10)?.output.split(separator: "\t").first)
    let all = Disk.measure(home.path + "/tree")
    #expect(all.bytes == Int64(du)! * 1024)
    let partial = Disk.measure(home.path + "/tree", skip: ["skipped"])
    #expect(all.bytes - partial.bytes >= 900_000)
    #expect(abs(partial.newest.timeIntervalSinceNow + 86_400) < 60)
}

@Suite struct CleanerTests {
    @Test func emptiesTheRootButKeepsItAndLinkTargets() throws {
        let home = try TemporaryHome()
        try home.file("Library/Caches/pip/http/blob", bytes: 200_000)
        try home.file("Documents/safe")
        try FileManager.default.createSymbolicLink(atPath: home.path + "/Library/Caches/pip/link", withDestinationPath: home.path + "/Documents")
        let outcome = home.cleaner.clean(cacheItem([home.path + "/Library/Caches/pip"]), running: idle)
        #expect(outcome.freed >= 200_000)
        #expect(outcome.skipped == 0)
        #expect(home.exists("Library/Caches/pip"))
        #expect(!home.exists("Library/Caches/pip/http"))
        #expect(home.exists("Documents/safe"))
    }

    @Test func leavesBlockedItemsAlone() throws {
        let home = try TemporaryHome()
        try home.file("Library/Caches/pip/blob")
        var item = cacheItem([home.path + "/Library/Caches/pip"])
        item.blockingProcesses = ["pip"]
        let busy = RunningThings(commandLines: ["/usr/bin/python3 /opt/bin/pip install x"])
        #expect(home.cleaner.clean(item, running: busy).skipped == 1)
        #expect(home.cleaner.clean(item, running: RunningThings(isComplete: false)).skipped == 1)
        #expect(home.exists("Library/Caches/pip/blob"))
    }

    @Test func skipsOnlyTheEntryInUse() throws {
        let home = try TemporaryHome()
        try home.file(".npm/_npx/aaa/x")
        try home.file(".npm/_npx/bbb/x")
        var item = cacheItem([home.path + "/.npm/_npx"])
        item.checksPathsInUse = true
        let running = RunningThings(commandLines: ["node \(home.path)/.npm/_npx/aaa/node_modules/.bin/server"])
        #expect(home.cleaner.clean(item, running: running).skipped == 1)
        #expect(home.exists(".npm/_npx/aaa/x"))
        #expect(!home.exists(".npm/_npx/bbb"))
    }

    @Test func removesOnlyOldEntries() throws {
        let home = try TemporaryHome()
        try home.file("scratch/old/x", daysOld: 10)
        try home.file("scratch/mixed/old", daysOld: 10)
        try home.file("scratch/mixed/new")
        _ = home.cleaner.clean(cacheItem([home.path + "/scratch"], action: .emptyOlderThan(days: 7)), running: idle)
        #expect(!home.exists("scratch/old"))
        #expect(home.exists("scratch/mixed/old"))
    }
}

@Suite struct ProjectScannerTests {
    @Test func findsOnlyDormantProjects() throws {
        let home = try TemporaryHome()
        try home.file("code/old/package.json", daysOld: 90)
        try home.file("code/old/node_modules/a/index.js")
        try home.file("code/old/target/notes.txt", daysOld: 90)
        try home.file("code/active/package.json", daysOld: 90)
        try home.file("code/active/src/app.js")
        try home.file("code/active/node_modules/a/index.js")
        let found = ProjectScanner(olderThanDays: 30).scan([home.path + "/code"])
        // "target" has no Cargo.toml next to it, so it is not build output.
        #expect(found.map(\.artifacts) == [[home.path + "/code/old/node_modules"]])

        _ = home.cleaner.clean(ProjectScanner.item(for: try #require(found.first)), running: idle)
        #expect(!home.exists("code/old/node_modules"))
        #expect(home.exists("code/old/package.json"))
        #expect(home.exists("code/old/target/notes.txt"))
    }

    @Test func keepsBuildFoldersTrackedByGit() throws {
        let git = try #require(DeveloperTools.git)
        let home = try TemporaryHome()
        try home.file("app/gradlew", daysOld: 90)
        try home.file("app/build/keep.txt", daysOld: 90)
        for arguments in [["init", "-q"], ["add", "-f", "build/keep.txt"]] {
            #expect(Shell.run(git, ["-C", home.path + "/app"] + arguments, timeout: 10)?.status == 0)
        }
        #expect(ProjectScanner(olderThanDays: 30).scan([home.path]).isEmpty)
        #expect(ProjectScanner(olderThanDays: 30, git: nil).scan([home.path]).isEmpty)
    }

    @Test func keepsBuildFoldersTrackedByANestedRepository() throws {
        let git = try #require(DeveloperTools.git)
        let home = try TemporaryHome()
        try home.file("work/package.json", daysOld: 90)
        try home.file("work/ios/Podfile", daysOld: 90)
        try home.file("work/ios/Pods/a.m", daysOld: 90)
        for arguments in [["init", "-q"], ["add", "-f", "Pods"]] {
            #expect(Shell.run(git, ["-C", home.path + "/work/ios"] + arguments, timeout: 10)?.status == 0)
        }
        #expect(ProjectScanner(olderThanDays: 30).scan([home.path]).isEmpty)
        #expect(ProjectScanner(olderThanDays: 30, git: nil).scan([home.path]).isEmpty)
    }

    @Test func keepsProjectsThatAreInUseAgain() throws {
        let home = try TemporaryHome()
        try home.file("code/app/package.json", daysOld: 90)
        try home.file("code/app/node_modules/a/index.js", daysOld: 90)
        let project = try #require(ProjectScanner(olderThanDays: 30).scan([home.path + "/code"]).first)
        let item = ProjectScanner.item(for: project)
        #expect(home.cleaner.clean(item, running: RunningThings(workingDirectories: [project.path])).skipped == 1)
        #expect(home.cleaner.clean(item, running: RunningThings(workingDirectories: nil)).skipped == 1)
        try home.file("code/app/index.js")
        #expect(home.cleaner.clean(item, running: idle).skipped == 1)
        #expect(home.exists("code/app/node_modules/a/index.js"))
    }

    @Test func guardRefusesFoldersThatAreNotArtifacts() throws {
        let home = try TemporaryHome()
        try home.file("code/app/src/main.swift")
        try home.file("code/app/Package.swift")
        #expect(throws: PathGuard.Refusal.notAnArtifact) { try PathGuard(home: home.path).checkArtifact(home.path + "/code/app/src") }
    }
}

@Suite struct ParsingTests {
    @Test func toolPathsIgnoreShellNoiseAndWrongFolders() {
        let paths = ToolPaths(values: ToolPaths.parse("Welcome!\nNPM=/bad/npm\n__GUST_PATHS__\nNPM=/Users/me/.npm\nPIP=/Users/me\nUV=\n"))
        #expect(paths.path("NPM", mustContain: ["npm"]) == "/Users/me/.npm")
        #expect(paths.path("PIP", mustContain: ["pip"]) == nil)
        #expect(paths.path("UV", mustContain: ["uv"]) == nil)
    }

    @Test func simulatorListing() {
        let json = #"{"devices":{"r":[{"udid":"A","state":"Shutdown","isAvailable":false,"dataPath":"/x"},{"udid":"B","state":"Booted","isAvailable":true}]}}"#
        #expect(Simulators.parse(json).filter { $0.isAvailable == false }.map(\.udid) == ["A"])
    }

    @Test func alertsAtMostOncePerDay() {
        let now = Date()
        #expect(Notifications.shouldAlert(free: 5_000_000_000, thresholdGB: 20, lastAlert: nil, now: now))
        #expect(!Notifications.shouldAlert(free: 5_000_000_000, thresholdGB: 20, lastAlert: now.addingTimeInterval(-3600), now: now))
        #expect(!Notifications.shouldAlert(free: 50_000_000_000, thresholdGB: 20, lastAlert: nil, now: now))
    }
}

@Test func npmExecParentsDoNotBlockTheCache() {
    #expect(!RunningThings(commandLines: ["npm exec some-mcp-server"]).isRunning(process: "npm"))
    #expect(RunningThings(commandLines: ["npm install"]).isRunning(process: "npm"))
    #expect(RunningThings(commandLines: ["node /opt/bin/npm-cli.js ci"]).isRunning(process: "npm"))
}

@Test func findsScriptsBehindInterpreterOptions() {
    #expect(RunningThings(commandLines: ["/opt/ruby -W1 --disable=gems,rubyopt /opt/homebrew/brew.rb upgrade"]).isRunning(process: "brew.rb"))
    #expect(RunningThings(commandLines: ["python3 -m pip install x"]).isRunning(process: "pip"))
    #expect(RunningThings(commandLines: ["php -d memory_limit=-1 /opt/bin/composer install"]).isRunning(process: "composer"))
    #expect(!RunningThings(commandLines: ["vim notes.txt pip"]).isRunning(process: "pip"))
}

@Test func seesProcessesInFoldersWithNonASCIINames() throws {
    let home = try TemporaryHome()
    try home.file("görsel-ş/a")
    let folder = home.path + "/görsel-ş"
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/tail")
    process.arguments = ["-f", folder + "/a"]
    process.currentDirectoryURL = URL(fileURLWithPath: folder)
    process.standardOutput = FileHandle.nullDevice
    try process.run()
    defer { process.terminate() }
    let running = RunningThings.current()
    #expect(running.mentions(folder + "/a"))
    #expect(running.workingDirectories?.contains(folder) == true)
}

@Test func cachesKeepDataThatCannotBeDownloadedAgain() throws {
    let home = try TemporaryHome()
    let caches = "Library/Caches/"
    for f in ["deno/npm/a", "deno/location_data/kv.sqlite3", "ms-playwright/chromium-1200/a", "ms-playwright/mcp-chrome-profile/Cookies",
              "pnpm/a"] { try home.file(caches + f) }
    try home.file("Library/pnpm/store/v10/links/a")
    let items = Catalog(home: home.path, applicationFolders: []).items()
    for id in ["deno", "playwright", "pnpm"] {
        #expect(home.cleaner.clean(try #require(items.first { $0.id == id }), running: idle).skipped == 0)
    }
    #expect(!home.exists(caches + "deno/npm/a") && !home.exists(caches + "ms-playwright/chromium-1200"))
    #expect(home.exists(caches + "deno/location_data/kv.sqlite3"))
    #expect(home.exists(caches + "ms-playwright/mcp-chrome-profile/Cookies"))
    #expect(home.exists("Library/pnpm/store/v10/links/a"))
}

@MainActor @Test func automaticCleaningIsWeeklyAndLeavesRiskyItemsOut() throws {
    #expect(!AppModel.autoCleanIsDue(last: nil))
    #expect(!AppModel.autoCleanIsDue(last: Date(timeIntervalSinceNow: -6 * 86_400)))
    #expect(AppModel.autoCleanIsDue(last: Date(timeIntervalSinceNow: -8 * 86_400)))
    let home = try TemporaryHome()
    try home.file(".npm/_cacache/a")
    try home.file("Library/Developer/Xcode/iOS DeviceSupport/a")
    let automatic = Catalog(home: home.path, applicationFolders: []).items().filter(\.isAutoCleanable).map(\.id)
    #expect(automatic == ["npm"])
}

@Test func catalogOnlyListsFoldersTheGuardAccepts() throws {
    let home = try TemporaryHome()
    for f in ["Library/Developer/Xcode/DerivedData/a", ".npm/_cacache/a", ".npm/_npx/a/b", ".cargo/registry/src/a", ".gradle/caches/a",
              ".cache/uv/a", "Library/Caches/Homebrew/a", "Library/Caches/JetBrains/WebStorm2025.1/caches/a"] { try home.file(f) }
    let pathGuard = PathGuard(home: home.path, extraRoots: [Catalog.claudeScratch])
    let roots = Catalog(home: home.path, applicationFolders: []).items().flatMap(\.roots)
    #expect(roots.count >= 8)
    for root in roots { try pathGuard.checkCache(root) }
}

// MARK: - Runtimes

@Suite struct RuntimeTests {
    @Test func readsTheListAndTellsDeviceRuntimesApart() throws {
        let json = #"{"A":{"identifier":"A","version":"27.2","build":"24B1","deletable":true,"sizeBytes":8,"state":"Ready","platformIdentifier":"com.apple.platform.iphonesimulator","runtimeIdentifier":"com.apple.CoreSimulator.SimRuntime.iOS-27-2"},"B":{"identifier":"B","version":"27.2","runtimeIdentifier":"com.apple.CoreSimulator.SimRuntime.iOS-27-2-iPhone19-4"}}"#
        let runtimes = try #require(Simulators.parseRuntimes(json))
        #expect(runtimes.map(\.device) == [nil, "iPhone19,4"])
        #expect(runtimes[0].title == "iOS 27.2 (24B1)")
        // An unreadable list must not look like an empty one, or a failed delete would count as done.
        #expect(Simulators.parseRuntimes("oops") == nil)
    }

    @Test func countsARuntimeAsDeletedOnlyOnceItIsGone() throws {
        let home = try TemporaryHome()
        let image = home.path + "/image"
        /// Lists the runtime under a new identifier after the delete command if `returns` is set.
        func delete(state: String = "Shutdown", returns: Bool = false, _ onDelete: String) throws -> CleanupOutcome {
            try home.file("image")
            try? FileManager.default.removeItem(atPath: home.path + "/unlisted")
            func entry(_ id: String) -> String { #"{"\#(id)":{"identifier":"\#(id)","sizeBytes":8,"path":"\#(image)"}}"# }
            let after = returns ? entry("B") : "{}"
            let tool = try fakeTool(home, """
            case "$*" in
              "runtime list -j") if [ -e '\(home.path)/unlisted' ]; then echo '\(after)'; else echo '\(entry("A"))'; fi ;;
              "list devices -j") echo '{"devices":{"r":[{"udid":"D","state":"\(state)","isAvailable":true}]}}' ;;
              "runtime delete A") \(onDelete) ;;
            esac
            """)
            return Simulators.deleteRuntime(image, simctl: tool, attempts: 2, interval: 0.01)
        }
        let unlist = "touch '\(home.path)/unlisted'"
        #expect(try delete("\(unlist); rm '\(image)'") == CleanupOutcome(freed: 8))
        #expect(try delete("exit 0") == CleanupOutcome(skipped: 1))
        #expect(try delete(unlist) == CleanupOutcome(skipped: 1), "the file is still there")
        #expect(try delete(returns: true, unlist) == CleanupOutcome(skipped: 1), "it only got a new identifier")
        #expect(try delete(state: "Booted", "\(unlist); rm '\(image)'") == CleanupOutcome(skipped: 1))
        #expect(home.exists("image"))
    }

    @Test func findsIdentifiersInDryRunOutput() {
        #expect(Simulators.identifiers(in: "Would delete 74C739A9-34A9-4EB5-9510-0CB2589F8D06 (iOS)") == ["74C739A9-34A9-4EB5-9510-0CB2589F8D06"])
        #expect(Simulators.identifiers(in: "No matching images found to delete").isEmpty)
    }
}

// MARK: - Worktrees

@Suite struct WorktreeTests {
    /// A repository with a remote and one pushed worktree in ".claude/worktrees".
    private struct Repository {
        let home: TemporaryHome
        let git: String
        var main: String { home.path + "/Documents/app" }
        var worktree: String { main + "/.claude/worktrees/fox" }

        init() throws {
            home = try TemporaryHome()
            git = try #require(DeveloperTools.git)
            try home.file("Documents/app/package.json")
            try Data("node_modules/\n.env\ndata/\n".utf8).write(to: URL(fileURLWithPath: home.path + "/Documents/app/.gitignore"))
            try run(["init", "-q", "--bare", home.path + "/remote.git"], in: home.path)
            try run(["init", "-q", "-b", "main"])
            try run(["remote", "add", "origin", home.path + "/remote.git"])
            try run(["add", "."])
            try commit(in: main)
            try run(["push", "-q", "origin", "main"])
            try run(["worktree", "add", "-q", "-b", "fox", worktree])
        }
        func run(_ arguments: [String], in folder: String? = nil) throws {
            let r = Shell.run(git, ["-C", folder ?? main] + arguments, timeout: 20)
            #expect(r?.status == 0, "\(arguments)")
        }
        func commit(in folder: String) throws {
            try run(["-c", "user.name=t", "-c", "user.email=t@example.com", "commit", "-q", "--allow-empty", "-m", "x"], in: folder)
        }
        /// As seen ten days from now, so that the worktree is no longer recent.
        var worktrees: Worktrees { Worktrees(home: home.path, git: git, now: Date(timeIntervalSinceNow: 10 * 86_400)) }
        func reason(_ folders: [String]? = ["/"]) throws -> String? {
            worktrees.keepReason(try #require(Worktrees.locate(worktree)), workingDirectories: folders)
        }
    }

    @Test func removesAPushedWorktreeWithItsBuildFolders() throws {
        let r = try Repository()
        try r.home.file("Documents/app/.claude/worktrees/fox/node_modules/a/index.js")
        #expect(try r.reason() == nil)
        #expect(r.worktrees.items(projectFolders: [r.home.path + "/Documents"]).map(\.title) == ["app · fox"])
        try PathGuard(home: r.home.path).checkWorktree(r.worktree)
        #expect(r.worktrees.remove(r.worktree, workingDirectories: ["/"]))
        #expect(!r.home.exists("Documents/app/.claude/worktrees/fox"))
        #expect(r.home.exists("Documents/app/package.json"))
        try r.run(["rev-parse", "--verify", "fox"])
    }

    @Test func keepsUncommittedAndUnpushedWork() throws {
        let r = try Repository()
        let new = try r.home.file("Documents/app/.claude/worktrees/fox/new.txt")
        #expect(try r.reason() != nil)
        #expect(!r.worktrees.remove(r.worktree, workingDirectories: ["/"]))
        try r.run(["add", "."], in: r.worktree)
        #expect(try r.reason() != nil)
        try r.commit(in: r.worktree)
        #expect(try r.reason() != nil)
        #expect(!r.worktrees.remove(r.worktree, workingDirectories: ["/"]))
        #expect(FileManager.default.fileExists(atPath: new))
        try r.run(["push", "-q", "origin", "fox"], in: r.worktree)
        #expect(try r.reason() == nil)
    }

    @Test func keepsChangesHiddenFromGitStatus() throws {
        let r = try Repository()
        try r.run(["update-index", "--assume-unchanged", "package.json"], in: r.worktree)
        try r.home.file("Documents/app/.claude/worktrees/fox/package.json", bytes: 9)
        #expect(try r.reason() != nil)
    }

    @Test func keepsIgnoredFilesThatExistOnlyThere() throws {
        let r = try Repository()
        try r.home.file("Documents/app/.claude/worktrees/fox/.env", bytes: 20)
        #expect(try r.reason() != nil)
        try r.home.file("Documents/app/.env", bytes: 20)
        #expect(try r.reason() == nil)
        try r.home.file("Documents/app/.claude/worktrees/fox/data/app.sqlite")
        #expect(try r.reason() != nil)
    }

    @Test func keepsWorktreesInUse() throws {
        let r = try Repository()
        #expect(try r.reason([r.worktree + "/src"]) != nil)
        #expect(try r.reason(nil) != nil)
        #expect(Worktrees(home: r.home.path, git: r.git).keepReason(try #require(Worktrees.locate(r.worktree)), workingDirectories: ["/"]) != nil)
        try r.run(["worktree", "lock", r.worktree])
        #expect(try r.reason() != nil)
    }

    @Test func guardAcceptsOnlyRealAgentWorktrees() throws {
        let r = try Repository()
        let pathGuard = PathGuard(home: r.home.path)
        try r.run(["worktree", "add", "-q", "-b", "mine", r.home.path + "/Documents/mine"])
        try r.home.file(".claude/worktrees/notes/a.txt")
        try r.home.file(".claude/settings.json")
        for bad in ["/Documents/app", "/Documents/mine", "/.claude", "/.claude/worktrees", "/.claude/worktrees/notes",
                    "/Documents/app/.claude", "/Documents/app/.claude/worktrees"] {
            #expect(throws: PathGuard.Refusal.self, "\(bad)") { try pathGuard.checkWorktree(r.home.path + bad) }
        }
    }

    @Test func findsNestedWorktreesInTheHomeFolder() throws {
        let r = try Repository()
        try FileManager.default.createDirectory(atPath: r.home.path + "/.codex/worktrees/ab12", withIntermediateDirectories: true)
        try r.run(["worktree", "add", "-q", "--detach", r.home.path + "/.codex/worktrees/ab12/app"])
        #expect(r.worktrees.items(projectFolders: []).map(\.title) == ["app · ab12"])
        try PathGuard(home: r.home.path).checkWorktree(r.home.path + "/.codex/worktrees/ab12/app")
    }
}

// MARK: - Tools that delete for themselves

/// Writes a shell script that stands in for a command line tool and logs its arguments.
private func fakeTool(_ home: TemporaryHome, _ body: String) throws -> String {
    let path = home.path + "/tool"
    try Data("#!/bin/sh\necho \"$@\" >> '\(home.path)/log'\n\(body)\n".utf8).write(to: URL(fileURLWithPath: path))
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
    return path
}

@Suite struct DockerTests {
    @Test func prunesImagesOnTheLocalSocketAndNeverVolumes() throws {
        let home = try TemporaryHome()
        let tool = try fakeTool(home, """
        case "$*" in
          *"context inspect"*) echo unix:///tmp/docker.sock ;;
          *"image prune"*) touch '\(home.path)/pruned' ;;
          *"system df"*) if [ -e '\(home.path)/pruned' ]; then left=0B; else left="1.5GB (75%)"; fi
            echo '{"Reclaimable":"'"$left"'","Size":"2GB","Type":"Images"}'
            echo '{"Reclaimable":"9GB (100%)","Size":"9GB","Type":"Local Volumes"}'
            echo '{"Reclaimable":"300MB","Size":"300MB","Type":"Build Cache"}' ;;
        esac
        """)
        let docker = Docker(executable: tool, environmentHost: nil)
        #expect(docker.items().map(\.bytes) == [1_500_000_000, 300_000_000])
        #expect(docker.items().allSatisfy { !$0.selectedByDefault && !$0.isAutoCleanable })
        #expect(docker.prune(.images) == CleanupOutcome(freed: 1_500_000_000))
        let log = try String(contentsOfFile: home.path + "/log", encoding: .utf8)
        #expect(log.contains("--host unix:///tmp/docker.sock image prune --all --force"))
        #expect(!log.contains("volume"))
        #expect(!log.contains("system prune"))
    }

    @Test func ignoresRemoteAndStoppedDocker() throws {
        let home = try TemporaryHome()
        #expect(Docker(executable: try fakeTool(home, "echo ssh://me@server"), environmentHost: nil).items().isEmpty)
        #expect(Docker(executable: try fakeTool(home, "exit 1"), environmentHost: "unix:///x").prune(.images).skipped == 1)
    }
}

@Suite struct ModelTests {
    @Test func listsHuggingFaceModelsOneByOne() throws {
        let home = try TemporaryHome()
        let hub = ".cache/huggingface/hub/"
        for name in ["models--org--small", "models--org--big", "datasets--org--d"] {
            try home.file(hub + name + "/blobs/a", bytes: 2_000_000)
            try home.file(hub + name + "/snapshots/1/config.json")
        }
        let items = ModelStore(home: home.path, ollama: Ollama(executable: nil)).items()
        #expect(items.map(\.title) == ["org/big", "org/small"])
        #expect(items.allSatisfy { !$0.selectedByDefault && !$0.isAutoCleanable })
        #expect(home.cleaner.clean(items[0], running: idle).skipped == 0)
        #expect(!home.exists(hub + "models--org--big"))
        #expect(home.exists(hub + "models--org--small/blobs/a"))
        #expect(throws: PathGuard.Refusal.self) {
            try PathGuard(home: home.path).checkModel(home.path + "/" + hub + "datasets--org--d", store: home.path + "/" + hub)
        }
    }

    @Test func listsLMStudioModels() throws {
        let home = try TemporaryHome()
        try home.file(".lmstudio/models/org/m/m.gguf")
        try home.file(".lmstudio/models/org/notes/a.txt")
        #expect(ModelStore(home: home.path, ollama: Ollama(executable: nil)).items().map(\.title) == ["m"])
    }

    @Test func keepsAModelThatIsOpen() throws {
        let home = try TemporaryHome()
        let blob = try home.file(".cache/huggingface/hub/models--a--b/blobs/x")
        let folder = home.path + "/.cache/huggingface/hub/models--a--b"
        #expect(!ModelStore.isOpen(folder))
        let handle = try #require(FileHandle(forReadingAtPath: blob))
        #expect(ModelStore.isOpen(folder))
        try handle.close()
    }

    @Test func ollamaCountsOnlyFilesNoOtherModelUses() throws {
        let home = try TemporaryHome()
        let store = home.path + "/.ollama/models"
        func manifest(_ path: String, _ layers: String) throws {
            let file = try home.file(".ollama/models/manifests/registry.ollama.ai/" + path)
            try Data(#"{"config":{"digest":"c-\#(path)","size":1},"layers":[\#(layers)]}"#.utf8).write(to: URL(fileURLWithPath: file))
        }
        try manifest("library/llama/8b", #"{"digest":"shared","size":5000000}"#)
        try manifest("me/tuned/latest", #"{"digest":"shared","size":5000000},{"digest":"own","size":700}"#)
        let models = Ollama.models(in: store)
        #expect(models.map(\.name) == ["llama:8b", "me/tuned:latest"])
        #expect(models.map(\.exclusive) == [1, 701])

        let failing = Ollama(executable: try fakeTool(home, "exit 0"))
        #expect(failing.removeFromServer("llama:8b", store: store).skipped == 1)
        let blob = try home.file(".ollama/models/blobs/sha256-a")
        let other = try home.file("elsewhere/blobs/sha256-a")
        func server(_ blob: String) throws -> Ollama {
            Ollama(executable: try fakeTool(home, "case $1 in show) echo 'FROM \(blob)' ;; rm) rm '\(models[0].manifest)' ;; esac"))
        }
        #expect(try server(other).removeFromServer("llama:8b", store: store).skipped == 1, "the server uses another store")
        #expect(FileManager.default.fileExists(atPath: models[0].manifest))
        let working = try server(blob)
        #expect(working.removeFromServer("llama:8b", store: store).skipped == 0)
        let loaded = Ollama(executable: try fakeTool(home, "[ $1 = show ] && echo 'FROM \(blob)'; [ $1 = ps ] && echo 'me/tuned:latest abc'; exit 0"))
        #expect(loaded.removeFromServer("me/tuned:latest", store: store).skipped == 1)
    }
}

// MARK: - Free space and growth

@Test func explainsSpaceThatDidNotComeBack() {
    let gb: Int64 = 1_000_000_000
    #expect(!CleanupOutcome(freed: 10 * gb, gained: 9 * gb).isShort)
    #expect(!CleanupOutcome(freed: 50_000_000, gained: 0).isShort)
    let short = CleanupOutcome(freed: 10 * gb, gained: gb, snapshots: 2)
    #expect(short.isShort)
    #expect(short.explanation.contains("snapshot"))
    #expect(!CleanupOutcome(freed: 10 * gb, gained: 9 * gb, snapshots: 2).explanation.contains("snapshot"))
    let plist = #"<plist version="1.0"><dict><key>Snapshots</key><array><dict/><dict/></array></dict></plist>"#
    #expect(Reclaim.parseSnapshots(plist) == 2)
    #expect(Reclaim.parseSnapshots("") == 0)
}

@Suite struct FolderTrashTests {
    /// Deletes instead of using the real Trash.
    private func trash(_ home: TemporaryHome, projects: [String] = [], cleanable: [CleanupItem] = []) -> FolderTrash {
        FolderTrash(pathGuard: PathGuard(home: home.path), projectFolders: projects, cleanable: cleanable) {
            try FileManager.default.removeItem(atPath: $0)
        }
    }

    @Test func putBackMakesFolderVisibleAgain() throws {
        let home = try TemporaryHome()
        try home.file("Library/Application Support/Example/data")
        let path = home.path + "/Library/Application Support/Example"
        let bin = home.path + "/TrashExample"
        let scanner = BigFolderScanner(home: home.path, minimum: 1)
        let original = scanner.scan(cleanable: [])
        #expect(original.map(\.path) == [path])
        let trash = FolderTrash(pathGuard: PathGuard(home: home.path)) {
            try FileManager.default.moveItem(atPath: $0, toPath: bin)
        }
        var pending = TrashedFolders()
        pending.record(Set(trash.move([path], openFiles: { [] }, running: { idle }).moved))
        #expect(scanner.scan(cleanable: []).isEmpty)
        #expect(pending.restored.isEmpty)
        try FileManager.default.moveItem(atPath: bin, toPath: path)
        let restored = pending.restored
        #expect(restored == [path])
        #expect(scanner.scan(cleanable: []) == original)
        pending.didScan(restored)
        #expect(pending.isEmpty)
    }

    @Test func movesKnownFoldersAndRefusesTheRest() throws {
        let home = try TemporaryHome()
        let good = ["Library/Application Support/Slack", ".rustup", ".local/share/uv", ".cache/prisma", "Library/Developer/Xcode/Archives"]
        let bad = ["Library/Application Support", "Library/Application Support/MobileSync", "Library/Application Support/Slack2/inner",
                   "Library/Application Support/com.apple.x", "Library/Application Support/Claude", "Library/Keychains", "Library/Caches",
                   "Library/Developer/CoreSimulator/Devices", "Library/Developer/Xcode/UntitledProjects",
                   "Library/Developer/Xcode/CodingAssistant", "Library/Developer/Xcode/UserData", "Library/pnpm", "Library/Caches/pnpm",
                   "Library/Caches/ms-playwright", "Library/Caches/JetBrains", ".cache/lm-studio", ".cache/huggingface",
                   ".ssh", ".claude", ".copilot", ".agents", ".supabase", ".fastlane", ".docker", ".colima", ".lima", ".orbstack",
                   ".some-new-tool", ".local/share/some-tool", ".local/bin", "Documents/work", "code/app"]
        for folder in good + bad { try home.file(folder + "/a") }
        let outcome = trash(home).move((good + bad).map { home.path + "/" + $0 }, openFiles: { [] }, running: { idle })
        #expect(outcome.moved == good.map { home.path + "/" + $0 })
        #expect(outcome.failed == bad.map { home.path + "/" + $0 })
        #expect(outcome.bytes > 0)
        for folder in good { #expect(!home.exists(folder)) }
        for folder in bad { #expect(home.exists(folder + "/a"), "\(folder)") }
    }

    @Test func keepsFoldersInUseAndEverythingWhenProcessesAreUnknown() throws {
        let home = try TemporaryHome()
        let open = try home.file(".cache/a/db")
        for folder in ["b", "bc", "d"] { try home.file(".cache/\(folder)/x") }
        let paths = ["a", "b", "bc", "d"].map { home.path + "/.cache/" + $0 }
        #expect(trash(home).move(paths, openFiles: { nil }, running: { idle }).failed == paths)
        #expect(trash(home).move(paths, openFiles: { [] }, running: { RunningThings(isComplete: false) }).failed == paths)
        // "bc" is named by a server, which must not hold back "b". "d" is the last word of a command.
        let running = RunningThings(commandLines: ["node \(paths[2])/server.js", "tool --data \(paths[3])"])
        let outcome = trash(home).move(paths, openFiles: { [open] }, running: { running })
        #expect(outcome.inUse == [paths[0], paths[2], paths[3]])
        #expect(outcome.moved == [paths[1]])
    }

    @Test func findsOpenFilesBehindALinkedParent() throws {
        let home = try TemporaryHome()
        let open = try home.file(".cache/uv/db")
        try home.file(".local/x")
        try FileManager.default.createSymbolicLink(atPath: home.path + "/.local/share", withDestinationPath: home.path + "/.cache")
        let path = home.path + "/.local/share/uv"
        #expect(trash(home).move([path], openFiles: { [open] }, running: { idle }).inUse == [path])
        #expect(home.exists(".cache/uv/db"))
    }

    @Test func refusesLinksAndProjectFolders() throws {
        let home = try TemporaryHome()
        try home.file("Documents/work/thesis.txt")
        try home.file(".cache/project/app/main.swift")
        let fm = FileManager.default
        try fm.createSymbolicLink(atPath: home.path + "/.cache/link", withDestinationPath: home.path + "/Documents/work")
        try fm.createSymbolicLink(atPath: home.path + "/code", withDestinationPath: home.path + "/.cache/project")
        #expect(trash(home).approve(home.path + "/.cache/link") == nil)
        #expect(trash(home).approve(home.path + "/.cache/project") != nil)
        for project in ["/.cache/project", "/.cache/project/app", "/.cache", "/code"] {
            #expect(trash(home, projects: [home.path + project]).approve(home.path + "/.cache/project") == nil, "\(project)")
        }
    }

    @Test func leavesSweepListCachesToTheSweepList() throws {
        let home = try TemporaryHome()
        for file in ["Library/Caches/tool/a", ".cache/other/inner/a", "Library/Application Support/Slack/Cache/a"] { try home.file(file) }
        var slack = cacheItem([home.path + "/Library/Application Support/Slack/Cache"])
        slack.blockingApps = [BlockingApp(name: "Slack", bundleID: "slack")]
        let trash = trash(home, cleanable: [cacheItem([home.path + "/Library/Caches/tool", home.path + "/.cache/other/inner"]), slack])
        #expect(trash.approve(home.path + "/Library/Caches/tool") == nil)
        #expect(trash.approve(home.path + "/.cache/other") == nil)
        let app = home.path + "/Library/Application Support/Slack"
        let open = RunningThings(bundleIDs: ["slack"], commandLines: ["/sbin/launchd"])
        #expect(trash.move([app], openFiles: { [] }, running: { open }).inUse == [app])
        #expect(trash.move([app], openFiles: { [] }, running: { idle }).moved == [app])
    }

    @Test func seesFilesOfOtherProcessesButNotItsOwn() throws {
        let home = try TemporaryHome()
        let (own, other) = (try home.file("own"), try home.file("other"))
        let handle = try #require(FileHandle(forReadingAtPath: own))
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sleep")
        process.arguments = ["30"]
        process.standardInput = FileHandle(forReadingAtPath: other)
        try process.run()
        defer { process.terminate(); try? handle.close() }
        let files = try #require(FolderTrash.openFiles())
        #expect(files.contains(other))
        #expect(!files.contains(own))
    }
}

@Suite struct GrowthTests {
    private let gb: Int64 = 1_000_000_000
    private func record(_ daysAgo: Double, _ sizes: [String: Int64], _ folders: [String] = []) -> SizeRecord {
        SizeRecord(date: Date(timeIntervalSinceNow: -daysAgo * 86_400), sizes: sizes, projectFolders: folders)
    }

    @Test func comparesWithTheRecordFromAWeekAgo() throws {
        let past = [record(12, ["/a": 0]), record(7, ["/a": 2 * gb, "/b": gb]), record(1, ["/a": 9 * gb])]
        let report = try #require(GrowthLog.report(record(0, ["/a": 10 * gb, "/b": gb, "/new": 3 * gb]), past: past))
        #expect(report.days == 7)
        #expect(report.folders.map(\.path) == ["/a", "/new"])
        #expect(report.folders.map(\.grown) == [8 * gb, 3 * gb])
        #expect(AppModel.alertBody(free: gb, found: gb, growth: report).contains("a, +"))
    }

    @Test func needsAnOlderRecordAndIgnoresNewProjectFolders() throws {
        #expect(GrowthLog.report(record(0, ["/a": gb]), past: [record(0.1, [:])]) == nil)
        let report = GrowthLog.report(record(0, ["/code/x": gb], ["/code"]), past: [record(2, [:])])
        #expect(report?.folders.isEmpty == true)
    }

    @Test func storesOneRecordPerDay() throws {
        let home = try TemporaryHome()
        let log = GrowthLog(file: URL(fileURLWithPath: home.path + "/Gust/sizes.json"))
        #expect(log.isDue())
        _ = log.add(record(20, ["/a": gb]))
        _ = log.add(record(2, ["/a": gb]))
        _ = log.add(record(0, ["/a": gb, "/tiny": 5]))
        _ = log.add(record(0, ["/a": gb]))
        #expect(log.records().count == 2)
        #expect(log.records().last?.sizes == ["/a": gb])
        #expect(!log.isDue())
    }
}

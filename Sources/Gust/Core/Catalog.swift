import Foundation

/// The list of things Gust may clean. Anything that is not listed here is left alone.
struct Catalog: Sendable {
    let home: String
    var tools = ToolPaths()
    var applicationFolders = ["/Applications"]

    static let claudeScratch = "/private/tmp/claude-\(getuid())"
    static let scratchDays = 7

    private static let xcode = BlockingApp(name: "Xcode", bundleID: "com.apple.dt.Xcode")
    private static let simulator = BlockingApp(name: "Simulator", bundleID: "com.apple.iphonesimulator")
    private static let androidStudio = BlockingApp(name: "Android Studio", bundleID: "com.google.android.studio")
    /// Chromium and VS Code cache folders. Cookies, local storage and settings live elsewhere.
    static let electronCaches = [
        "Cache", "Code Cache", "GPUCache", "DawnWebGPUCache", "DawnGraphiteCache", "GraphiteDawnCache",
        "CachedData", "CachedExtensionVSIXs", "component_crx_cache",
    ]

    func items() -> [CleanupItem] {
        let refetch = t("Gerektiğinde yeniden indirilir.", "Downloaded again when needed.")
        var list: [CleanupItem] = [
            CleanupItem(id: "derived-data", category: .xcode, title: "DerivedData",
                        detail: t("Derleme çıktıları ve indeksler. Sonraki derlemede yeniden oluşur.",
                                  "Build output and indexes. Rebuilt on your next build."),
                        roots: ["\(home)/Library/Developer/Xcode/DerivedData"] + customDerivedData(),
                        blockingApps: [Self.xcode], blockingProcesses: ["xcodebuild"]),
            CleanupItem(id: "device-support", category: .xcode, title: t("Cihaz destek dosyaları", "Device support"),
                        detail: t("Bağladığın cihazlardan kopyalanır. Cihazı tekrar bağlayınca geri gelir.",
                                  "Copied from devices you connect. Comes back when you reconnect one."),
                        roots: ["iOS", "watchOS", "tvOS", "visionOS"].map { "\(home)/Library/Developer/Xcode/\($0) DeviceSupport" },
                        blockingApps: [Self.xcode], selectedByDefault: false),
            CleanupItem(id: "xcode-docs", category: .xcode, title: t("Dokümantasyon önbelleği", "Documentation cache"),
                        detail: refetch, roots: ["\(home)/Library/Developer/Xcode/DocumentationCache"],
                        blockingApps: [Self.xcode]),
            CleanupItem(id: "swiftpm", category: .xcode, title: "Swift Package Manager", detail: refetch,
                        roots: ["\(home)/Library/Caches/org.swift.swiftpm"],
                        blockingApps: [Self.xcode], blockingProcesses: ["swift-build", "swift-package", "xcodebuild"]),
            CleanupItem(id: "previews", category: .xcode, title: t("Önizleme verileri", "Preview data"),
                        detail: t("SwiftUI önizlemelerinin simülatörleri. Önizleme açılınca yeniden oluşur.",
                                  "Simulators used by SwiftUI previews. Created again when you open a preview."),
                        roots: ["\(home)/Library/Developer/Xcode/UserData/Previews"], blockingApps: [Self.xcode]),
            CleanupItem(id: "sim-unavailable", category: .xcode, title: t("Kullanılamayan simülatörler", "Unavailable simulators"),
                        detail: t("Runtime'ı artık yüklü olmayan simülatörleri siler.",
                                  "Deletes simulators whose runtime is no longer installed."),
                        roots: [], action: .deleteUnavailableSimulators, blockingApps: [Self.simulator], selectedByDefault: false),
            CleanupItem(id: "sim-erase", category: .xcode, title: t("Simülatör verileri", "Simulator data"),
                        detail: t("Tüm simülatörlerdeki uygulama ve verileri siler. Bu veriler geri gelmez.",
                                  "Erases apps and data in every simulator. That data does not come back."),
                        roots: [], action: .eraseSimulators, blockingApps: [Self.simulator, Self.xcode],
                        selectedByDefault: false),

            CleanupItem(id: "npm", category: .javascript, title: "npm", detail: refetch,
                        roots: roots(["\(home)/.npm"], tools.path("NPM", mustContain: ["npm"])).map { $0 + "/_cacache" },
                        blockingProcesses: ["npm"]),
            CleanupItem(id: "npx", category: .javascript, title: "npx",
                        detail: t("npx ile çalışan paketler ve MCP sunucuları. Çalışanlar atlanır.",
                                  "Packages and MCP servers run through npx. Running ones are skipped."),
                        roots: roots(["\(home)/.npm"], tools.path("NPM", mustContain: ["npm"])).map { $0 + "/_npx" },
                        checksPathsInUse: true, selectedByDefault: false),
            CleanupItem(id: "pnpm", category: .javascript, title: "pnpm",
                        detail: t("Paket deposu. Mevcut node_modules klasörleri çalışmaya devam eder.",
                                  "Package store. Existing node_modules folders keep working."),
                        roots: roots(["\(home)/Library/Caches/pnpm", "\(home)/Library/pnpm/store"],
                                     tools.path("PNPM", mustContain: ["pnpm"])).filter { !Self.isLinkedStore($0) },
                        blockingProcesses: ["pnpm"]),
            CleanupItem(id: "yarn", category: .javascript, title: "Yarn", detail: refetch,
                        roots: roots(["\(home)/Library/Caches/Yarn"], tools.path("YARN", mustContain: ["yarn"])),
                        blockingProcesses: ["yarn"]),
            CleanupItem(id: "bun", category: .javascript, title: "Bun", detail: refetch,
                        roots: ["\(home)/.bun/install/cache"], blockingProcesses: ["bun", "bunx"]),
            CleanupItem(id: "deno", category: .javascript, title: "Deno", detail: refetch,
                        // Its sibling location_data holds localStorage and Deno KV databases.
                        roots: ["deps", "remote", "gen", "npm", "registries"].map { "\(home)/Library/Caches/deno/\($0)" },
                        blockingProcesses: ["deno"]),
            CleanupItem(id: "node-gyp", category: .javascript, title: "node-gyp", detail: refetch,
                        roots: ["\(home)/Library/Caches/node-gyp"], blockingProcesses: ["npm", "node-gyp"]),

            CleanupItem(id: "pip", category: .python, title: "pip", detail: refetch,
                        roots: roots(["\(home)/Library/Caches/pip"], tools.path("PIP", mustContain: ["pip"])),
                        blockingProcesses: ["pip", "pip3"]),
            CleanupItem(id: "uv", category: .python, title: "uv", detail: refetch,
                        roots: roots(["\(home)/.cache/uv"], tools.path("UV", mustContain: ["uv"])),
                        blockingProcesses: ["uv", "uvx"]),

            CleanupItem(id: "cocoapods", category: .mobile, title: "CocoaPods", detail: refetch,
                        roots: ["\(home)/Library/Caches/CocoaPods"], blockingProcesses: ["pod"]),
            CleanupItem(id: "carthage", category: .mobile, title: "Carthage", detail: refetch,
                        roots: ["\(home)/Library/Caches/org.carthage.CarthageKit"], blockingProcesses: ["carthage"]),
            CleanupItem(id: "gradle", category: .mobile, title: "Gradle", detail: refetch,
                        roots: roots(["\(home)/.gradle"], tools.path("GRADLE", mustContain: ["gradle"])).map { $0 + "/caches" },
                        blockingApps: [Self.androidStudio], blockingProcesses: ["gradle"]),

            CleanupItem(id: "playwright", category: .browsers, title: "Playwright", detail: refetch,
                        roots: roots(["\(home)/Library/Caches/ms-playwright", "\(home)/Library/Caches/ms-playwright-go"],
                                     tools.path("PLAYWRIGHT", mustContain: ["playwright"])),
                        checksPathsInUse: true,
                        // Playwright MCP keeps signed-in browser profiles in the same folder. "1." is the Go driver.
                        entryPrefixes: ["chromium", "firefox", "webkit", "ffmpeg", "1."]),
            CleanupItem(id: "puppeteer", category: .browsers, title: "Puppeteer", detail: refetch,
                        roots: ["\(home)/.cache/puppeteer"], checksPathsInUse: true),
            CleanupItem(id: "cypress", category: .browsers, title: "Cypress", detail: refetch,
                        roots: ["\(home)/Library/Caches/Cypress"], blockingProcesses: ["Cypress", "cypress"], checksPathsInUse: true),

            CleanupItem(id: "claude-scratch", category: .editors, title: t("Claude geçici dosyaları", "Claude scratch files"),
                        detail: t("\(Self.scratchDays) gündür dokunulmamış oturum dosyaları.",
                                  "Session files untouched for \(Self.scratchDays) days."),
                        roots: [Self.claudeScratch], action: .emptyOlderThan(days: Self.scratchDays), checksPathsInUse: true,
                        selectedByDefault: false),
            CleanupItem(id: "jetbrains", category: .editors, title: t("JetBrains önbellekleri", "JetBrains caches"),
                        detail: t("Proje indeksleri. Büyük projelerde yeniden indeksleme uzun sürer. Local History'ye dokunulmaz.",
                                  "Project indexes. Reindexing big projects takes a while. Local History is not touched."),
                        roots: jetBrainsCaches(), blockingApps: jetBrainsApps, selectedByDefault: false),

            CleanupItem(id: "homebrew", category: .other, title: "Homebrew", detail: refetch,
                        roots: roots(["\(home)/Library/Caches/Homebrew"], tools.path("BREW", mustContain: ["homebrew"])),
                        blockingProcesses: ["brew", "brew.rb"]),
            CleanupItem(id: "go", category: .other, title: "Go", detail: t("Derlenmiş paketler. Sonraki derlemede yeniden oluşur.",
                                                                          "Compiled packages. Rebuilt on your next build."),
                        roots: roots(["\(home)/Library/Caches/go-build"], tools.path("GO", mustContain: ["go-build", "gocache"])),
                        blockingProcesses: ["go"]),
            CleanupItem(id: "cargo", category: .other, title: "Cargo", detail: refetch,
                        roots: roots(["\(home)/.cargo"], tools.path("CARGO", mustContain: ["cargo"]))
                            .flatMap { [$0 + "/registry/cache", $0 + "/registry/src"] },
                        blockingProcesses: ["cargo", "rustc", "rust-analyzer"]),
            CleanupItem(id: "composer", category: .other, title: "Composer", detail: refetch,
                        roots: ["\(home)/Library/Caches/composer", "\(home)/.composer/cache"],
                        blockingProcesses: ["composer", "composer.phar"]),
            CleanupItem(id: "electron", category: .other, title: "Electron", detail: refetch,
                        roots: ["\(home)/Library/Caches/electron"]),
        ]
        list += electronApps()
        return list.compactMap { item in
            var item = item
            item.roots = Self.unique(item.roots).filter(Disk.isDirectory)
            let usesSimctl = item.action == .deleteUnavailableSimulators || item.action == .eraseSimulators
            return item.roots.isEmpty && !usesSimctl ? nil : item
        }
    }

    private func roots(_ defaults: [String], _ custom: String?) -> [String] { defaults + (custom.map { [$0] } ?? []) }

    /// Drops duplicates and folders that sit inside another root of the same item.
    static func unique(_ paths: [String]) -> [String] {
        var result: [String] = []
        for path in Set(paths.map { PathGuard.canonical($0) ?? $0 }).sorted()
        where !result.contains(where: { PathGuard.isInside(path, $0) }) { result.append(path) }
        return result
    }

    /// With pnpm's global virtual store, node_modules links into the store and breaks without it.
    private static func isLinkedStore(_ store: String) -> Bool {
        ([store] + Disk.children(store)).contains { Disk.isDirectory($0 + "/links") }
    }

    private func customDerivedData() -> [String] {
        guard let path = CFPreferencesCopyAppValue("IDECustomDerivedDataLocation" as CFString, "com.apple.dt.Xcode" as CFString) as? String,
              (path as NSString).lastPathComponent == "DerivedData", path.hasPrefix(home + "/") else { return [] }
        return [path]
    }

    private var jetBrainsApps: [BlockingApp] {
        [("IntelliJ IDEA", "intellij"), ("IntelliJ IDEA CE", "intellij.ce"), ("PyCharm", "pycharm"), ("PyCharm CE", "pycharm.ce"),
         ("WebStorm", "WebStorm"), ("PhpStorm", "PhpStorm"), ("GoLand", "goland"), ("CLion", "CLion"), ("Rider", "rider"),
         ("RubyMine", "rubymine"), ("DataGrip", "datagrip"), ("RustRover", "rustrover")]
            .map { BlockingApp(name: $0.0, bundleID: "com.jetbrains." + $0.1) } + [Self.androidStudio]
    }

    /// Only index and cache subfolders of versioned IDE folders; LocalHistory is a sibling of these.
    private func jetBrainsCaches() -> [String] {
        let versioned = Disk.children("\(home)/Library/Caches/JetBrains") + Disk.children("\(home)/Library/Caches/Google")
        return versioned
            .filter { ($0 as NSString).lastPathComponent.range(of: #"^[A-Za-z]+[0-9]{4}\.[0-9.]+$"#, options: .regularExpression) != nil }
            .flatMap { folder in ["caches", "index", "compile-server"].map { folder + "/" + $0 } }
    }

    /// One item per installed Electron app that has cache folders.
    private func electronApps() -> [CleanupItem] {
        applicationFolders.flatMap(Disk.children).compactMap { app in
            guard app.hasSuffix(".app"),
                  FileManager.default.fileExists(atPath: app + "/Contents/Frameworks/Electron Framework.framework"),
                  let info = NSDictionary(contentsOfFile: app + "/Contents/Info.plist"),
                  let bundleID = info["CFBundleIdentifier"] as? String else { return nil }
            let fileName = ((app as NSString).lastPathComponent as NSString).deletingPathExtension
            // VS Code is the one common app whose data folder matches none of its names.
            var names = [fileName, info["CFBundleName"] as? String, info["CFBundleDisplayName"] as? String].compactMap { $0 }
            if bundleID == "com.microsoft.VSCode" { names = ["Code"] }
            let caches = names.filter { !$0.isEmpty && !$0.contains("/") && !$0.hasPrefix(".") }.flatMap { name in
                Self.electronCaches.map { "\(home)/Library/Application Support/\(name)/\($0)" }
            }
            return CleanupItem(
                id: "electron:" + bundleID, category: .editors, title: fileName,
                detail: t("Web önbelleği ve eski güncelleme dosyaları. Uygulama açılınca yeniden oluşur.",
                          "Web cache and old update files. Rebuilt when you reopen the app."),
                roots: caches + ["\(home)/Library/Caches/\(bundleID).ShipIt"],
                blockingApps: [BlockingApp(name: fileName, bundleID: bundleID)])
        }
    }
}

import AppKit
import SwiftUI

@main
enum Main {
    // Must stay synchronous. In an async main, the event loop would run inside a main-actor job,
    // and no other main-actor task could ever start.
    static func main() {
        Preferences.registerDefaults()
        let arguments = CommandLine.arguments
        if arguments.contains("--scan") {
            Task.detached {
                await printScan(projectFolders: arguments.drop { $0 != "--projects" }.dropFirst().map { $0 })
                exit(0)
            }
            dispatchMain()
        }
        MainActor.assumeIsolated {
            let app = NSApplication.shared
            if arguments.contains("--test-notification") {
                Task { await testNotification(); exit(0) }
                app.run()
            }
            #if DEBUG
            if let index = arguments.firstIndex(of: "--snapshot"), index + 1 < arguments.count {
                Task { await Snapshot.write(to: arguments[index + 1]); exit(0) }
                app.run()
            }
            #endif
            let delegate = AppDelegate()
            app.delegate = delegate
            app.setActivationPolicy(.accessory)
            withExtendedLifetime(delegate) { app.run() }
        }
    }

    /// Asks for permission if needed, posts a notification and prints how it went.
    @MainActor private static func testNotification() async {
        let notifications = Notifications()
        notifications.start()
        await notifications.refresh()
        print("before: \(notifications.permission)")
        if notifications.permission != .allowed { await notifications.request() }
        if notifications.permission == .allowed {
            await notifications.post("test", title: "Gust", body: t("Bildirimler çalışıyor.", "Notifications work."))
            try? await Task.sleep(for: .seconds(1))
        }
        print("after: \(notifications.permission), problem: \(notifications.problem ?? "none")")
    }

    /// Prints what a scan finds. Deletes nothing.
    private static func printScan(projectFolders: [String]) async {
        let home = PathGuard.canonical(NSHomeDirectory()) ?? NSHomeDirectory()
        let start = Date()
        let items = await Scanner(home: home, projectFolders: projectFolders,
                                  dormantDays: UserDefaults.standard.integer(forKey: Preferences.dormantDays)).items()
        let elapsed = Date().timeIntervalSince(start)
        for item in items {
            print([formatBytes(item.bytes), item.category.title, item.title, (item.keepReason ?? item.blockedBy).map { "[\($0)]" } ?? ""].joined(separator: "\t"))
            item.roots.forEach { print("\t" + $0) }
        }
        print(t("Tarama süresi", "Scan time") + ": " + elapsed.formatted(.number.precision(.fractionLength(2))) + " s")
        print("\n" + t("Büyük klasörler", "Big folders"))
        for folder in BigFolderScanner(home: home).scan(cleanable: items) {
            print([formatBytes(folder.bytes), folder.path].joined(separator: "\t"))
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let model = AppModel()
    private var statusItem: NSStatusItem?
    private lazy var windows = WindowPresenter(model: model)
    private lazy var popover = GlassPopover(content: AnyView(PopoverView(windows: windows).environment(model)))

    func applicationDidFinishLaunching(_ notification: Notification) {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.image = NSImage(systemSymbolName: "wind", accessibilityDescription: "Gust")
        item.button?.imagePosition = .imageLeading
        item.button?.target = self
        item.button?.action = #selector(togglePopover)
        item.button?.sendAction(on: [.leftMouseDown, .rightMouseDown])
        statusItem = item

        model.onSpaceChange = { [weak self] in self?.updateTitle() }
        updateTitle()
        windows.willShow = { [weak self] in self?.popover.close() }
        popover.onVisibilityChange = { [weak self] visible in
            self?.statusItem?.button?.highlight(visible)
            self?.model.popoverVisibilityChanged(visible)
        }
        model.notifications.onOpen = { [weak self] in self?.showPopover() }
        model.notifications.start()
        model.start()
        if !UserDefaults.standard.bool(forKey: Preferences.onboarded) { windows.show(.welcome) }
    }

    /// Opening the app again from Finder shows the popover.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        showPopover()
        return false
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        Task { await model.notifications.refresh() }
    }

    private func updateTitle() {
        statusItem?.button?.title = model.space.map { " " + formatBytes($0.free) } ?? ""
    }

    @objc private func togglePopover() { popover.isVisible ? popover.close() : showPopover() }

    private func showPopover() {
        model.popoverOpened()
        popover.show(below: statusItem?.button)
    }
}

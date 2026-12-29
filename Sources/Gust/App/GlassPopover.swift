import AppKit
import SwiftUI

/// The menu bar panel. A menu bar scene draws its own opaque background, so this uses a
/// transparent window and lets the glass be the only surface.
@MainActor
final class GlassPopover {
    private final class Panel: NSPanel {
        var onCancel: () -> Void = {}
        override var canBecomeKey: Bool { true }
        override func cancelOperation(_ sender: Any?) { onCancel() }
    }

    var onVisibilityChange: (Bool) -> Void = { _ in }
    var isVisible: Bool { panel.isVisible }
    private let panel: Panel
    private var clickMonitor: Any?
    private weak var statusButton: NSStatusBarButton?
    private var size = CGSize(width: 332, height: 440)
    /// Middle of the status item, and the bottom edge of the menu bar.
    private var anchor = NSPoint.zero

    init(content: AnyView) {
        panel = Panel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel],
                      backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.isReleasedWhenClosed = false
        panel.title = "Gust"
        panel.onCancel = { [weak self] in self?.close() }

        let root = content
            .panelGlass()
            .padding(Self.margin)
            .fixedSize()
            .onGeometryChange(for: CGSize.self, of: \.size) { [weak self] size in
                self?.size = size
                self?.place()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        let host = NSHostingView(rootView: root)
        host.sizingOptions = []
        panel.contentView = host
    }

    /// Room around the glass for its shadow.
    private static let margin: CGFloat = 16

    func show(below button: NSStatusBarButton?) {
        statusButton = button
        if let window = button?.window {
            anchor = NSPoint(x: window.frame.midX, y: window.frame.minY)
        } else if let screen = NSScreen.main {
            anchor = NSPoint(x: screen.visibleFrame.maxX, y: screen.visibleFrame.maxY)
        }
        place()
        panel.alphaValue = 0
        panel.makeKeyAndOrderFront(nil)
        NSAnimationContext.runAnimationGroup { $0.duration = 0.12; panel.animator().alphaValue = 1 }
        onVisibilityChange(true)
        if clickMonitor == nil {
            clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
                MainActor.assumeIsolated {
                    // A click on the status item can reach this monitor too. Closing here would make
                    // the button's own action find the panel closed and open it again.
                    guard let self, !self.isMouseOverStatusItem else { return }
                    self.close()
                }
            }
        }
    }

    func close() {
        guard panel.isVisible else { return }
        panel.orderOut(nil)
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        clickMonitor = nil
        onVisibilityChange(false)
    }

    private var isMouseOverStatusItem: Bool {
        // The outset covers the topmost row of pixels, which `contains` leaves out.
        statusButton?.window?.frame.insetBy(dx: 0, dy: -1).contains(NSEvent.mouseLocation) ?? false
    }

    /// Keeps the top edge in place while the height changes.
    private func place() {
        let screen = NSScreen.screens.first { $0.frame.contains(anchor) } ?? NSScreen.main
        var x = anchor.x - size.width / 2
        if let visible = screen?.visibleFrame {
            x = min(max(x, visible.minX - Self.margin + 8), visible.maxX - size.width + Self.margin - 8)
        }
        panel.setFrame(NSRect(x: x, y: anchor.y - size.height + Self.margin - 6, width: size.width, height: size.height), display: true)
    }
}

/// Opens the regular windows. Each exists once.
@MainActor
final class WindowPresenter {
    enum Kind { case welcome, settings, bigFolders }
    var willShow: () -> Void = {}
    private let model: AppModel
    private var windows: [Kind: NSWindow] = [:]

    init(model: AppModel) { self.model = model }

    func show(_ kind: Kind) {
        willShow()
        let window = windows[kind] ?? make(kind)
        windows[kind] = window
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    private func make(_ kind: Kind) -> NSWindow {
        let (title, view): (String, AnyView) = switch kind {
        case .welcome: ("", AnyView(WelcomeView { [weak self] in self?.windows[.welcome]?.close() }))
        case .settings: (t("Gust Ayarları", "Gust Settings"), AnyView(SettingsView()))
        case .bigFolders: (t("Büyük ve büyüyen klasörler", "Big and growing folders"), AnyView(BigFoldersView()))
        }
        let window = NSWindow(contentViewController: NSHostingController(rootView: view.environment(model)))
        window.title = title
        window.styleMask = [.titled, .closable, .fullSizeContentView]
        if kind == .bigFolders { window.styleMask.formUnion([.resizable, .miniaturizable]) }
        window.titlebarAppearsTransparent = kind == .welcome
        window.isReleasedWhenClosed = false
        // The size has to be final before centring.
        window.layoutIfNeeded()
        window.setContentSize(kind == .bigFolders ? NSSize(width: 560, height: 480) : window.contentView?.fittingSize ?? window.frame.size)
        window.center()
        return window
    }
}

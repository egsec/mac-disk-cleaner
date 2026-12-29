import AppKit
import OSLog
import UserNotifications

/// Posts notifications and knows whether macOS lets them through.
@MainActor @Observable
final class Notifications: NSObject, UNUserNotificationCenterDelegate {
    enum Permission: Equatable { case unknown, notAsked, denied, allowed }

    private(set) var permission = Permission.unknown
    /// Why macOS refused the last request, if it gave a reason.
    private(set) var problem: String?
    @ObservationIgnored var onOpen: () -> Void = {}
    @ObservationIgnored private let log = Logger(subsystem: "com.efegurkan.gustapp", category: "notifications")

    /// The notification centre traps in a process without an app bundle, such as the tests.
    private var center: UNUserNotificationCenter? {
        Bundle.main.bundleURL.pathExtension == "app" ? .current() : nil
    }

    func start() { center?.delegate = self }

    func refresh() async {
        guard let center else { return }
        permission = switch await center.notificationSettings().authorizationStatus {
        case .authorized, .provisional: .allowed
        case .denied: .denied
        case .notDetermined: .notAsked
        default: .unknown
        }
    }

    @discardableResult
    func request() async -> Bool {
        guard let center else { return false }
        problem = nil
        do { _ = try await center.requestAuthorization(options: [.alert, .sound]) } catch {
            problem = error.localizedDescription
            log.error("Authorization failed: \(error, privacy: .public)")
        }
        await refresh()
        return permission == .allowed
    }

    func post(_ identifier: String, title: String, body: String) async {
        guard let center else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        do { try await center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: nil)) } catch {
            problem = error.localizedDescription
            log.error("Could not post: \(error, privacy: .public)")
        }
    }

    static func openSystemSettings() {
        let id = Bundle.main.bundleIdentifier ?? ""
        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(id)") {
            NSWorkspace.shared.open(url)
        }
    }

    nonisolated static func shouldAlert(free: Int64, thresholdGB: Int, lastAlert: Date?, now: Date = Date()) -> Bool {
        guard free < Int64(thresholdGB) * 1_000_000_000 else { return false }
        return lastAlert.map { now.timeIntervalSince($0) >= 86_400 } ?? true
    }

    // Without this, macOS hides notifications while Gust is the active app.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async
        -> UNNotificationPresentationOptions { [.banner, .list, .sound] }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        await MainActor.run { onOpen() }
    }
}

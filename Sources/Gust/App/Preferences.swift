import Foundation
import ServiceManagement

struct CleanRecord: Codable, Equatable, Identifiable, Sendable {
    var date: Date
    var bytes: Int64
    var automatic: Bool
    var id: Date { date }
}

enum Preferences {
    static let onboarded = "onboarded"
    static let alertsEnabled = "alertsEnabled"
    static let thresholdGB = "thresholdGB"
    static let projectFolders = "projectFolders"
    static let dormantDays = "dormantDays"
    static let lastAlert = "lastAlert"
    static let hiddenItems = "hiddenItems"
    static let history = "history"
    static let autoClean = "autoClean"
    static let lastAutoClean = "lastAutoClean"
    static let savedScan = "savedScan"

    static func registerDefaults() {
        UserDefaults.standard.register(defaults: [alertsEnabled: false, thresholdGB: 20, dormantDays: 30])
    }

    static var opensAtLogin: Bool { SMAppService.mainApp.status == .enabled }

    static func setOpensAtLogin(_ on: Bool) throws {
        if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
    }
}

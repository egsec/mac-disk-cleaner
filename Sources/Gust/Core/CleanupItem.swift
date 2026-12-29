import Foundation

enum CleanupCategory: String, CaseIterable, Codable, Sendable {
    case xcode, javascript, python, mobile, browsers, editors, docker, models, other, worktrees, projects

    var title: String {
        switch self {
        case .xcode: "Xcode"
        case .javascript: "JavaScript"
        case .python: "Python"
        case .mobile: t("Mobil bağımlılıklar", "Mobile dependencies")
        case .browsers: t("Test tarayıcıları", "Test browsers")
        case .editors: t("Editörler ve AI araçları", "Editors and AI tools")
        case .docker: "Docker"
        case .models: t("AI modelleri", "AI models")
        case .other: t("Diğer araçlar", "Other tools")
        case .worktrees: t("AI agent worktree'leri", "AI agent worktrees")
        case .projects: t("Atıl projeler", "Dormant projects")
        }
    }

    var symbol: String {
        switch self {
        case .xcode: "hammer"
        case .javascript: "curlybraces"
        case .python: "chevron.left.forwardslash.chevron.right"
        case .mobile: "iphone"
        case .browsers: "globe"
        case .editors: "sparkles"
        case .docker: "cube.box"
        case .models: "brain"
        case .other: "shippingbox"
        case .worktrees: "arrow.triangle.branch"
        case .projects: "moon.zzz"
        }
    }
}

enum CleanupAction: Equatable, Codable, Sendable {
    /// Deletes what is inside each root and keeps the root.
    case emptyRoots
    /// Deletes entries of each root in which nothing changed for this many days.
    case emptyOlderThan(days: Int)
    /// Deletes the roots themselves. Used for project build folders.
    case removeRoots
    case deleteUnavailableSimulators
    case eraseSimulators
    case deleteRuntime(key: String)
    /// Removes the git worktree in the only root, through git.
    case removeWorktree
    /// Deletes the model folder in the only root. The store is the folder that holds all models.
    case removeModel(store: String)
    case removeOllamaModel(name: String, store: String)
    case pruneDocker(DockerPart)
}

enum DockerPart: String, Codable, Sendable { case images, buildCache }

struct BlockingApp: Equatable, Codable, Sendable {
    let name: String
    let bundleID: String
}

struct CleanupItem: Identifiable, Equatable, Codable, Sendable {
    let id: String
    let category: CleanupCategory
    let title: String
    var detail: String
    var roots: [String]
    var action: CleanupAction = .emptyRoots
    var blockingApps: [BlockingApp] = []
    var blockingProcesses: [String] = []
    /// Skips entries whose path appears in a running command line.
    var checksPathsInUse = false
    var selectedByDefault = true
    /// Only entries whose names start with one of these are deleted. Nil means all of them.
    var entryPrefixes: [String]?
    /// The project the build folders belong to.
    var project: String?

    var bytes: Int64 = 0
    var blockedBy: String?
    /// Why Gust refuses to delete this item, such as work that exists nowhere else.
    var keepReason: String?

    var isSelectable: Bool { blockedBy == nil && keepReason == nil }

    /// Automatic cleaning only covers plain caches that tools fetch or build again by themselves.
    var isAutoCleanable: Bool { action == .emptyRoots && selectedByDefault && category != .projects }
}

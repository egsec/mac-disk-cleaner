import Foundation

struct DormantProject: Equatable, Sendable {
    let path: String
    let artifacts: [String]
    let lastTouched: Date
}

/// Finds build folders in projects nobody has worked on for a while.
struct ProjectScanner: Sendable {
    var olderThanDays: Int
    var now = Date()
    var git: String? = DeveloperTools.git

    /// Folder name, and the files that must sit next to it. One of them is enough.
    /// They prove that a tool can create the folder again.
    static let artifactMarkers: [String: [String]] = [
        "node_modules": ["package.json"], ".next": ["package.json"], ".nuxt": ["package.json"],
        ".svelte-kit": ["package.json"], ".turbo": ["package.json"], ".parcel-cache": ["package.json"],
        "Pods": ["Podfile"], ".build": ["Package.swift"], "target": ["Cargo.toml"],
        ".dart_tool": ["pubspec.yaml"], ".gradle": ["gradlew"],
        "build": ["pubspec.yaml", "gradlew", "build.gradle", "build.gradle.kts"],
        ".venv": ["requirements.txt", "pyproject.toml"], "venv": ["requirements.txt", "pyproject.toml"],
    ]
    private static let projectMarkers = [
        ".git", "package.json", "Podfile", "Package.swift", "Cargo.toml", "pubspec.yaml",
        "gradlew", "requirements.txt", "pyproject.toml",
    ]

    static func isArtifact(_ path: String) -> Bool {
        let url = URL(fileURLWithPath: path)
        let name = url.lastPathComponent
        guard let markers = artifactMarkers[name], Disk.isDirectory(path) else { return false }
        let fm = FileManager.default
        if name.hasSuffix("venv"), !fm.fileExists(atPath: path + "/pyvenv.cfg") { return false }
        let parent = url.deletingLastPathComponent().path
        return markers.contains { fm.fileExists(atPath: parent + "/" + $0) }
    }

    func scan(_ roots: [String]) -> [DormantProject] {
        Catalog.unique(roots).flatMap { projects(in: $0, depth: 0) }.compactMap(inspect)
    }

    func projects(in folder: String, depth: Int) -> [String] {
        if Task.isCancelled { return [] }
        if Self.projectMarkers.contains(where: { FileManager.default.fileExists(atPath: folder + "/" + $0) }) { return [folder] }
        guard depth < 4 else { return [] }
        return subfolders(folder).flatMap { projects(in: $0, depth: depth + 1) }
    }

    private func subfolders(_ folder: String) -> [String] {
        Disk.children(folder).filter {
            let name = ($0 as NSString).lastPathComponent
            return !name.hasPrefix(".") && Self.artifactMarkers[name] == nil && Disk.isDirectory($0)
        }
    }

    private func artifacts(in folder: String, depth: Int) -> [String] {
        let own = Self.artifactMarkers.keys.sorted().map { folder + "/" + $0 }.filter(Self.isArtifact)
        guard depth < 4 else { return own }
        return own + subfolders(folder).flatMap { artifacts(in: $0, depth: depth + 1) }
    }

    /// Returns nil if the project is still in use or has nothing to remove.
    func inspect(_ project: String) -> DormantProject? {
        let found = artifacts(in: project, depth: 0)
        guard !found.isEmpty else { return nil }
        var newest = Disk.measure(project, skip: Set(Self.artifactMarkers.keys).union([".git"])).newest
        // Commits, checkouts and fetches count as work too.
        for file in [".git/logs/HEAD", ".git/FETCH_HEAD"] {
            if let date = try? FileManager.default.attributesOfItem(atPath: project + "/" + file)[.modificationDate] as? Date {
                newest = max(newest, date)
            }
        }
        guard newest > .distantPast, now.timeIntervalSince(newest) > Double(olderThanDays) * 86_400 else { return nil }
        let removable = found.filter { !isTracked($0) }
        return removable.isEmpty ? nil : DormantProject(path: project, artifacts: removable, lastTouched: newest)
    }

    /// True if git tracks files in the folder, or if that cannot be ruled out.
    private func isTracked(_ artifact: String) -> Bool {
        // Asked from the folder next to it, because a project can contain other repositories.
        let folder = (artifact as NSString).deletingLastPathComponent
        let hasRepository = Self.isInRepository(folder)
        guard let git else { return hasRepository }
        // fsmonitor is switched off because a repository's config could make it run a program.
        guard let r = Shell.run(git, ["-c", "core.fsmonitor=false", "-C", folder, "ls-files", "--", artifact],
                                environment: ["GIT_OPTIONAL_LOCKS": "0"], timeout: 15) else { return true }
        return r.status == 0 ? !r.output.isEmpty : hasRepository
    }

    private static func isInRepository(_ folder: String) -> Bool {
        var folder = folder
        while folder != "/", !folder.isEmpty {
            if FileManager.default.fileExists(atPath: folder + "/.git") { return true }
            folder = (folder as NSString).deletingLastPathComponent
        }
        return false
    }

    static func item(for project: DormantProject) -> CleanupItem {
        let age = project.lastTouched.formatted(.relative(presentation: .named))
        let names = Set(project.artifacts.map { ($0 as NSString).lastPathComponent }).sorted().joined(separator: ", ")
        return CleanupItem(
            id: "project:" + project.path, category: .projects,
            title: (project.path as NSString).lastPathComponent,
            detail: t("Son değişiklik: \(age). Silinecek: \(names)", "Last changed \(age). Removes \(names)"),
            roots: project.artifacts, action: .removeRoots, checksPathsInUse: true, selectedByDefault: false,
            project: project.path)
    }
}

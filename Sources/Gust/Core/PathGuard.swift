import Foundation

/// Every path Gust deletes goes through here first, no matter which scanner found it.
struct PathGuard: Sendable {
    enum Refusal: Error, Equatable { case notAbsolute, symlink, outsideAllowedArea, protected, notAnArtifact }

    let home: String
    /// Folders outside home that may be cleaned, such as the Claude scratch folder.
    let extraRoots: [String]

    /// Neither these folders nor anything in them is ever deleted.
    private static let sealed = [
        "Library/Keychains", "Library/Mail", "Library/Messages", "Library/Mobile Documents",
        "Library/CloudStorage", "Library/Preferences", "Library/Containers", "Library/Group Containers",
        "Library/Photos", "Library/Safari", ".ssh", ".gnupg", ".config", ".aws", ".kube",
        ".claude", ".codex", ".gemini", ".cursor",
    ]
    /// Personal folders. Only build output of a recognised project may be deleted in them.
    private static let personal = ["Documents", "Desktop", "Downloads", "Pictures", "Movies", "Music", "Public"]
    /// These folders are never deleted or emptied themselves; specific subfolders may be.
    private static let containers = [
        "Library", "Library/Caches", "Library/Application Support", "Library/Developer",
        "Library/Developer/Xcode", "Library/Developer/CoreSimulator", "Library/Logs",
        ".cache", ".npm", ".cargo", ".gradle", ".bun", ".local", ".local/share",
    ]

    /// Hidden folders in home that may go to the Trash from the big folders window. All others may hold
    /// credentials, settings or work, so a tool Gust does not know is refused.
    private static let trashableHidden = [
        ".rustup", ".cocoapods", ".thumbnails", ".npm-global", ".nvm", ".pyenv", ".rbenv", ".konan", ".vscode",
        ".local/share/uv", ".local/share/mise", ".local/share/fnm",
        "Library/Developer/Xcode/Archives", "Library/Developer/Xcode/Products", "Library/Developer/CoreSimulator/Caches",
    ]
    /// Their subfolders may go to the Trash, apart from the ones in `managedElsewhere`.
    private static let trashableParents = ["Library/Application Support", "Library/Caches", ".cache"]
    /// Another tool manages these, or they hold personal data, credentials, AI settings or Gust's own records.
    private static let managedElsewhere = [
        "MobileSync", "AddressBook", "CallHistoryDB", "CloudDocs", "FileProvider", "iCloud", "Knowledge", "Gust",
        "Claude", "Claude-3p", "ChatGPT", "OpenAI", "Codex", "Cursor", "Windsurf", "Antigravity", "Copilot", "GitHub Copilot",
        "LM Studio", "Ollama", "Docker Desktop", "OrbStack", "1Password", "Bitwarden", "KeePassXC",
        "Google", "Chromium", "Firefox", "BraveSoftware", "Microsoft Edge", "Arc", "Vivaldi", "zen", "JetBrains",
    ].map { "Library/Application Support/" + $0 } + [
        // Local History, Deno KV databases, signed-in browser profiles, and a store that node_modules may link into.
        "Library/Caches/JetBrains", "Library/Caches/Google", "Library/Caches/deno", "Library/Caches/pnpm",
        "Library/Caches/ms-playwright", "Library/Caches/ms-playwright-go", "Library/Caches/ms-playwright-mcp",
        ".cache/huggingface", ".cache/lm-studio", ".cache/pnpm",
    ]

    init(home: String, extraRoots: [String] = []) {
        self.home = Self.canonical(home) ?? home
        // /private/tmp is open to every user, so a link or someone else's folder there is ignored.
        self.extraRoots = extraRoots.filter(Self.isOwnFolder).compactMap(Self.canonical)
    }

    private static func isOwnFolder(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR && info.st_uid == getuid()
    }

    static func canonical(_ path: String) -> String? {
        guard let p = realpath(path, nil) else { return nil }
        defer { free(p) }
        return String(cString: p)
    }

    /// Applies the check that fits the action. Tools that delete for themselves have no roots to check.
    func check(_ root: String, for action: CleanupAction) throws {
        switch action {
        case .emptyRoots, .emptyOlderThan: try checkCache(root)
        case .removeRoots: try checkArtifact(root)
        case .removeWorktree: try checkWorktree(root)
        case .removeModel(let store): try checkModel(root, store: store)
        case .deleteUnavailableSimulators, .eraseSimulators, .deleteRuntime, .removeOllamaModel, .pruneDocker: break
        }
    }

    /// Validates a cache folder, or an entry inside one.
    func checkCache(_ path: String) throws {
        let real = try resolve(path)
        if !Self.isInside(real, home), extraRoots.contains(where: { Self.isInside(real, $0) || Self.same(real, $0) }) { return }
        let relative = try relativeToHome(real)
        if Self.personal.contains(where: { Self.same(relative, $0) || Self.isInside(relative, $0) }) {
            throw Refusal.protected
        }
    }

    /// Validates a build folder that belongs to a project.
    func checkArtifact(_ path: String) throws {
        let real = try resolve(path)
        _ = try relativeToHome(real)
        guard ProjectScanner.isArtifact(real) else { throw Refusal.notAnArtifact }
    }

    /// Validates a worktree of an AI agent. It may lie in an agent's otherwise sealed folder.
    func checkWorktree(_ path: String) throws {
        let real = try resolve(path)
        guard Self.isInside(real, home) else { throw Refusal.outsideAllowedArea }
        let relative = String(real.dropFirst(home.count + 1))
        let others = Self.sealed.filter { !Worktrees.agentFolders.contains($0) }
        if others.contains(where: { Self.same(relative, $0) || Self.isInside(relative, $0) }) { throw Refusal.protected }
        guard Worktrees.locate(real)?.path == real else { throw Refusal.notAnArtifact }
    }

    /// Validates a folder picked in the big folders window and returns its path without symlinks.
    func checkBigFolder(_ path: String) throws -> String {
        let real = try resolve(path)
        let relative = try relativeToHome(real)
        let parent = (relative as NSString).deletingLastPathComponent
        guard Disk.isDirectory(real), !(relative as NSString).lastPathComponent.lowercased().hasPrefix("com.apple."),
              !Self.managedElsewhere.contains(where: { Self.same(relative, $0) }),
              Self.trashableHidden.contains(where: { Self.same(relative, $0) })
                || Self.trashableParents.contains(where: { Self.same(parent, $0) }) else { throw Refusal.protected }
        return real
    }

    /// Validates the folder of one downloaded AI model.
    func checkModel(_ path: String, store: String) throws {
        try checkCache(path)
        guard ModelStore.isModel(path, store: store) else { throw Refusal.notAnArtifact }
    }

    /// Rejects a path that is a symlink itself, and resolves symlinks in its parents.
    private func resolve(_ path: String) throws -> String {
        guard path.hasPrefix("/"), !path.split(separator: "/").contains("..") else { throw Refusal.notAbsolute }
        let url = URL(fileURLWithPath: path)
        var info = stat()
        guard lstat(url.path, &info) == 0, let parent = Self.canonical(url.deletingLastPathComponent().path) else {
            throw Refusal.outsideAllowedArea
        }
        if info.st_mode & S_IFMT == S_IFLNK { throw Refusal.symlink }
        return parent == "/" ? "/" + url.lastPathComponent : parent + "/" + url.lastPathComponent
    }

    private func relativeToHome(_ real: String) throws -> String {
        guard Self.isInside(real, home) else { throw Refusal.outsideAllowedArea }
        let relative = String(real.dropFirst(home.count + 1))
        if Self.sealed.contains(where: {
            Self.same(relative, $0) || Self.isInside(relative, $0) || Self.isInside($0, relative)
        }) { throw Refusal.protected }
        if (Self.containers + Self.personal).contains(where: { Self.same(relative, $0) }) { throw Refusal.protected }
        return relative
    }

    // The default macOS file system ignores case, so comparisons do too.
    static func same(_ a: String, _ b: String) -> Bool { a.lowercased() == b.lowercased() }
    static func isInside(_ path: String, _ folder: String) -> Bool {
        path.lowercased().hasPrefix(folder.lowercased() + "/")
    }
}

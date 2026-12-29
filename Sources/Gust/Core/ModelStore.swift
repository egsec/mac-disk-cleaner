import Foundation

/// Lists downloaded AI models one by one. None is ever selected by default.
struct ModelStore: Sendable {
    let home: String
    var tools = ToolPaths()
    var ollama = Ollama()

    func items() -> [CleanupItem] { huggingFace() + lmStudio() + ollama.items(stores: ollamaStores) }

    /// A folder counts as a model only if it has the shape its tool gives it.
    static func isModel(_ path: String, store: String) -> Bool {
        guard let path = PathGuard.canonical(path), let store = PathGuard.canonical(store), PathGuard.isInside(path, store),
              Disk.isDirectory(path) else { return false }
        let parts = path.dropFirst(store.count + 1).split(separator: "/")
        if parts.count == 1 {
            return parts[0].hasPrefix("models--") && Disk.isDirectory(path + "/blobs") && Disk.isDirectory(path + "/snapshots")
        }
        return parts.count == 2 && (store as NSString).lastPathComponent == "models" && Disk.children(path).contains {
            ["gguf", "safetensors", "bin"].contains(($0 as NSString).pathExtension.lowercased())
        }
    }

    // MARK: Hugging Face

    private func huggingFace() -> [CleanupItem] {
        var stores = [home + "/.cache/huggingface/hub"]
        if let custom = tools.path("HF", mustContain: ["hub", "huggingface", "hf"]) { stores.append(custom) }
        if let custom = tools.path("HF_HOME", mustContain: ["huggingface", "hf"]) { stores.append(custom + "/hub") }
        return models(in: stores) { [$0] }.map { path, store in
            let name = (path as NSString).lastPathComponent.dropFirst("models--".count).replacing("--", with: "/", maxReplacements: 1)
            return CleanupItem(
                id: "model:" + path, category: .models, title: String(name),
                detail: t("Hugging Face modeli. Kullanan program yeniden indirir.", "Hugging Face model. The program that uses it downloads it again."),
                roots: [path], action: .removeModel(store: store), checksPathsInUse: true, selectedByDefault: false)
        }
    }

    // MARK: LM Studio

    private func lmStudio() -> [CleanupItem] {
        models(in: [home + "/.lmstudio/models", home + "/.cache/lm-studio/models"], candidates: Disk.children).map { path, store in
            CleanupItem(
                id: "model:" + path, category: .models, title: (path as NSString).lastPathComponent,
                detail: t("LM Studio modeli. Uygulamadan yeniden indirilir; klasöre kendin koyduğun modeller geri gelmez.",
                          "LM Studio model. Download it again in the app; models you put there yourself do not come back."),
                roots: [path], action: .removeModel(store: store),
                blockingApps: [BlockingApp(name: "LM Studio", bundleID: "ai.elementlabs.lmstudio")],
                checksPathsInUse: true, selectedByDefault: false)
        }
    }

    private func models(in stores: [String], candidates: (String) -> [String]) -> [(String, String)] {
        Catalog.unique(stores.filter(Disk.isDirectory)).flatMap { store in
            Disk.children(store).filter(Disk.isDirectory).flatMap(candidates)
                .filter { Self.isModel($0, store: store) }.map { ($0, store) }
        }
    }

    private var ollamaStores: [String] {
        Catalog.unique(([home + "/.ollama/models"] + [tools.path("OLLAMA", mustContain: ["ollama", "models"])].compactMap { $0 })
            .filter(Disk.isDirectory))
    }

    /// True if a process has one of the model's files open. Links are left out, they point at the same files.
    static func isOpen(_ path: String) -> Bool {
        let files = (Disk.children(path) + Disk.children(path + "/blobs")).filter {
            var info = stat()
            return lstat($0, &info) == 0 && info.st_mode & S_IFMT == S_IFREG
        }
        guard !files.isEmpty else { return false }
        guard let r = Shell.run("/usr/sbin/lsof", ["-w", "-t", "--"] + files, timeout: 20) else { return true }
        return !r.output.isEmpty
    }
}

/// Ollama shares files between models, so only Ollama itself may delete one.
struct Ollama: Sendable {
    var executable: String? = Tool.find("ollama", also: ["/Applications/Ollama.app/Contents/Resources/ollama"])
    /// Always the local server, whatever OLLAMA_HOST says.
    private static let address = "127.0.0.1:11434"

    struct Model: Equatable, Sendable {
        let name: String
        let manifest: String
        let total: Int64
        /// Bytes no other model uses, which is what deleting it frees.
        let exclusive: Int64
    }
    private struct Manifest: Decodable {
        struct Layer: Decodable { let digest: String; let size: Int64 }
        let config: Layer?
        let layers: [Layer]?
    }

    static func models(in store: String) -> [Model] {
        let root = store + "/manifests"
        var found: [(name: String, path: String, blobs: [String: Int64])] = []
        for host in Disk.children(root) { for owner in Disk.children(host) { for model in Disk.children(owner) { for tag in Disk.children(model) {
            guard let data = FileManager.default.contents(atPath: tag),
                  let manifest = try? JSONDecoder().decode(Manifest.self, from: data) else { continue }
            let layers = (manifest.layers ?? []) + [manifest.config].compactMap { $0 }
            found.append((name(tag.dropFirst(root.count + 1).split(separator: "/").map(String.init)), tag,
                          Dictionary(layers.map { ($0.digest, $0.size) }) { first, _ in first }))
        } } } }
        var uses: [String: Int] = [:]
        for model in found { for digest in model.blobs.keys { uses[digest, default: 0] += 1 } }
        return found.map { model in
            Model(name: model.name, manifest: model.path, total: model.blobs.values.reduce(0, +),
                  exclusive: model.blobs.filter { uses[$0.key] == 1 }.values.reduce(0, +))
        }
    }

    /// The short name Ollama shows: host and owner are left out when they are the defaults.
    private static func name(_ parts: [String]) -> String {
        var prefix = Array(parts.prefix(2))
        if prefix.first == "registry.ollama.ai" {
            prefix.removeFirst()
            if prefix.first == "library" { prefix.removeFirst() }
        }
        return (prefix + [parts[2]]).joined(separator: "/") + ":" + parts[3]
    }

    func items(stores: [String]) -> [CleanupItem] {
        let models = stores.flatMap { store in Self.models(in: store).map { ($0, store) } }.filter { $0.0.total >= Scanner.minimumBytes }
        guard !models.isEmpty else { return [] }
        let reason = executable != nil && isServing ? nil : t("silmek için Ollama'yı aç", "open Ollama to delete it")
        return models.map { model, store in
            let shared = model.total - model.exclusive
            var detail = t("Ollama modeli. ollama pull ile yeniden indirilir; kendi oluşturdukların geri gelmez.",
                           "Ollama model. Download it again with ollama pull; models you created yourself do not come back.")
            if shared > 0 {
                detail += " " + t("\(formatBytes(shared)) başka modellerle ortak, o kısım kalır.", "\(formatBytes(shared)) is shared with other models and stays.")
            }
            // The same model can sit in an old store too. Each copy needs its own row.
            let isDefaultStore = store.hasSuffix("/.ollama/models")
            if !isDefaultStore { detail += " " + (store as NSString).abbreviatingWithTildeInPath }
            return CleanupItem(id: "ollama:" + model.name + (isDefaultStore ? "" : "@" + store), category: .models, title: model.name, detail: detail, roots: [],
                               action: .removeOllamaModel(name: model.name, store: store), selectedByDefault: false,
                               bytes: model.exclusive, keepReason: reason)
        }
    }

    /// Asked over HTTP, because the command line tool would start the app.
    private var isServing: Bool {
        Shell.run("/usr/bin/curl", ["-sf", "--noproxy", "*", "-m", "2", "http://\(Self.address)/api/version"], timeout: 5)?.status == 0
    }

    /// "ollama rm" deletes from the store the server uses, which may not be the one the model was listed from.
    private func serves(_ name: String, from store: String) -> Bool {
        guard let executable, let r = Shell.run(executable, ["show", "--modelfile", name], environment: ["OLLAMA_HOST": Self.address],
                                                timeout: 10), r.status == 0, let store = PathGuard.canonical(store) else { return false }
        return r.output.split(separator: "\n").contains { line in
            guard line.hasPrefix("FROM /"), let blob = PathGuard.canonical(String(line.dropFirst(5))) else { return false }
            return PathGuard.isInside(blob, store)
        }
    }

    func remove(_ name: String, store: String) -> CleanupOutcome {
        guard isServing else { return CleanupOutcome(skipped: 1) }
        return removeFromServer(name, store: store)
    }

    func removeFromServer(_ name: String, store: String) -> CleanupOutcome {
        let environment = ["OLLAMA_HOST": Self.address]
        guard let executable, !name.hasPrefix("-"), Self.models(in: store).contains(where: { $0.name == name }),
              serves(name, from: store),
              let loaded = Shell.run(executable, ["ps"], environment: environment, timeout: 10), loaded.status == 0,
              !loaded.output.split(separator: "\n").contains(where: { $0.split(separator: " ").first.map(String.init) == name })
        else { return CleanupOutcome(skipped: 1) }
        let before = Disk.measure(store).bytes
        let r = Shell.run(executable, ["rm", name], environment: environment, timeout: 120)
        let isGone = !Self.models(in: store).contains { $0.name == name }
        return CleanupOutcome(freed: max(0, before - Disk.measure(store).bytes), skipped: r?.status == 0 && isGone ? 0 : 1)
    }
}

import Foundation

/// Finds command line tools without the user's PATH, which apps do not get.
enum Tool {
    static func find(_ name: String, also: [String] = []) -> String? {
        (["/usr/local/bin/", "/opt/homebrew/bin/"].map { $0 + name } + also).first(where: FileManager.default.isExecutableFile)
    }
}

/// Clears images and build cache with Docker's own commands. The disk image file is never touched,
/// and neither are volumes, because they may hold databases.
struct Docker: Sendable {
    var executable: String? = Tool.find("docker", also: [
        "/Applications/Docker.app/Contents/Resources/bin/docker", NSHomeDirectory() + "/.docker/bin/docker",
        NSHomeDirectory() + "/.orbstack/bin/docker",
    ])
    var environmentHost = ProcessInfo.processInfo.environment["DOCKER_HOST"]

    /// Docker can be set up to control another computer. Only a local socket is accepted.
    private func localHost() -> String? {
        var host = environmentHost
        if host == nil, let executable,
           let r = Shell.run(executable, ["context", "inspect", "--format", "{{.Endpoints.docker.Host}}"], timeout: 10), r.status == 0 {
            host = r.output.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return host?.hasPrefix("unix://") == true ? host : nil
    }

    private func run(_ arguments: [String], timeout: TimeInterval) -> String? {
        guard let executable, let host = localHost(),
              let r = Shell.run(executable, ["--host", host] + arguments, timeout: timeout), r.status == 0 else { return nil }
        return r.output
    }

    /// Bytes each part can free, or nil if Docker is not running.
    func reclaimable() -> [DockerPart: Int64]? {
        run(["system", "df", "--format", "{{json .}}"], timeout: 30).map(Self.parse)
    }

    static func parse(_ output: String) -> [DockerPart: Int64] {
        struct Row: Decodable { let `Type`: String; let Reclaimable: String }
        var result: [DockerPart: Int64] = [:]
        for line in output.split(separator: "\n") {
            guard let row = try? JSONDecoder().decode(Row.self, from: Data(line.utf8)) else { continue }
            switch row.Type {
            case "Images": result[.images] = bytes(row.Reclaimable)
            case "Build Cache": result[.buildCache] = bytes(row.Reclaimable)
            default: break
            }
        }
        return result
    }

    /// Reads sizes such as "1.25GB (40%)".
    static func bytes(_ text: String) -> Int64 {
        guard let match = text.firstMatch(of: /^([0-9.]+)\s*([kKMGT]?)B/), let value = Double(match.1) else { return 0 }
        let factor: Double = switch match.2.lowercased() { case "k": 1e3; case "m": 1e6; case "g": 1e9; case "t": 1e12; default: 1 }
        return Int64(value * factor)
    }

    func items() -> [CleanupItem] {
        guard executable != nil, let sizes = reclaimable() else { return [] }
        let later = t("Boşalan yerin diske yansıması birkaç dakika sürebilir. Volume'lara dokunulmaz.",
                      "The space can take a few minutes to show up. Volumes are not touched.")
        return [
            CleanupItem(id: "docker-images", category: .docker, title: t("Kullanılmayan imajlar", "Unused images"),
                        detail: t("Hiçbir container'ın kullanmadığı imajlar. Yerelde derleyip push'lamadıkların geri gelmez.",
                                  "Images no container uses. Ones you built here and never pushed do not come back.") + " " + later,
                        roots: [], action: .pruneDocker(.images), selectedByDefault: false, bytes: sizes[.images] ?? 0),
            CleanupItem(id: "docker-build-cache", category: .docker, title: "Build cache",
                        detail: t("Sonraki derlemede yeniden oluşur.", "Created again on your next build.") + " " + later,
                        roots: [], action: .pruneDocker(.buildCache), selectedByDefault: false, bytes: sizes[.buildCache] ?? 0),
        ]
    }

    func prune(_ part: DockerPart) -> CleanupOutcome {
        let command = part == .images ? ["image", "prune", "--all", "--force"] : ["builder", "prune", "--all", "--force"]
        guard let before = reclaimable()?[part], run(command, timeout: 600) != nil,
              let after = reclaimable()?[part] else { return CleanupOutcome(skipped: 1) }
        return CleanupOutcome(freed: max(0, before - after))
    }
}

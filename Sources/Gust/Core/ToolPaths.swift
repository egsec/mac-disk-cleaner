import Foundation

/// Asks the user's shell where the tools keep their caches, because many people move them.
struct ToolPaths: Equatable, Codable, Sendable {
    private(set) var values: [String: String] = [:]

    init(values: [String: String] = [:]) { self.values = values }

    /// A path is only accepted if one of its components contains an expected word. A tool that
    /// reports "/Users/me" by mistake must not turn that folder into a cleanup target.
    func path(_ key: String, mustContain words: [String]) -> String? {
        guard let value = values[key], value.hasPrefix("/") else { return nil }
        let parts = value.lowercased().split(separator: "/")
        return parts.contains { part in words.contains { part.contains($0) } } ? value : nil
    }

    private static let marker = "__GUST_PATHS__"
    private static let script = """
    echo \(marker)
    echo "NPM=$(npm config get cache 2>/dev/null)"
    echo "PNPM=$(pnpm store path 2>/dev/null)"
    echo "YARN=$(yarn cache dir 2>/dev/null)"
    echo "PIP=$(pip3 cache dir 2>/dev/null)"
    echo "UV=$(uv cache dir 2>/dev/null)"
    echo "BREW=$(brew --cache 2>/dev/null)"
    echo "GO=$(go env GOCACHE 2>/dev/null)"
    echo "GRADLE=$GRADLE_USER_HOME"
    echo "CARGO=$CARGO_HOME"
    echo "PLAYWRIGHT=$PLAYWRIGHT_BROWSERS_PATH"
    echo "HF=$HF_HUB_CACHE"
    echo "HF_HOME=$HF_HOME"
    echo "OLLAMA=$OLLAMA_MODELS"
    """

    static func resolve() -> ToolPaths {
        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        let supported = ["zsh", "bash"].contains((shell as NSString).lastPathComponent)
        let result = Shell.run(supported ? shell : "/bin/zsh", ["-ilc", script], timeout: 15)
        return ToolPaths(values: parse(result?.output ?? ""))
    }

    static func parse(_ output: String) -> [String: String] {
        guard let start = output.range(of: marker) else { return [:] }
        var values: [String: String] = [:]
        for line in output[start.upperBound...].split(separator: "\n") {
            let pair = line.split(separator: "=", maxSplits: 1)
            if pair.count == 2 { values[String(pair[0])] = pair[1].trimmingCharacters(in: .whitespaces) }
        }
        return values
    }
}

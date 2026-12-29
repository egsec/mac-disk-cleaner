import Foundation

struct CommandResult: Sendable {
    let status: Int32
    let output: String
}

enum Shell {
    /// Apps start without a locale, and ps and lsof then escape every letter outside ASCII.
    static let utf8 = ["LC_ALL": "en_US.UTF-8"]

    /// Runs a command and returns its stdout, or nil if it could not start or timed out.
    /// With `includesErrors`, stderr is part of the output.
    /// Output goes through a temporary file: a pipe can hang when a login shell leaves
    /// a background child holding the write end.
    static func run(_ executable: String, _ arguments: [String],
                    environment: [String: String] = [:], includesErrors: Bool = false, timeout: TimeInterval) -> CommandResult? {
        let fm = FileManager.default
        let out = fm.temporaryDirectory.appendingPathComponent("gust-\(UUID().uuidString)")
        guard fm.createFile(atPath: out.path, contents: nil, attributes: [.posixPermissions: 0o600]),
              let handle = try? FileHandle(forWritingTo: out) else { return nil }
        defer { try? handle.close(); try? fm.removeItem(at: out) }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.environment = ProcessInfo.processInfo.environment.merging(environment) { $1 }
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = handle
        process.standardError = includesErrors ? handle : FileHandle.nullDevice
        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        do { try process.run() } catch { return nil }
        if done.wait(timeout: .now() + timeout) == .timedOut {
            // Interactive shells ignore SIGTERM.
            kill(process.processIdentifier, SIGKILL)
            return nil
        }
        let data = (try? Data(contentsOf: out)) ?? Data()
        return CommandResult(status: process.terminationStatus, output: String(decoding: data, as: UTF8.self))
    }
}

/// Finds Apple's developer tools without triggering the "install command line tools" dialog.
enum DeveloperTools {
    static let directory: String? = {
        guard let r = Shell.run("/usr/bin/xcode-select", ["-p"], timeout: 5), r.status == 0 else { return nil }
        let path = r.output.trimmingCharacters(in: .whitespacesAndNewlines)
        return path.isEmpty ? nil : path
    }()

    static var git: String? { tool("usr/bin/git") }
    static var simctl: String? { tool("usr/bin/simctl") }

    private static func tool(_ relative: String) -> String? {
        guard let directory else { return nil }
        let path = directory + "/" + relative
        return FileManager.default.isExecutableFile(atPath: path) ? path : nil
    }
}

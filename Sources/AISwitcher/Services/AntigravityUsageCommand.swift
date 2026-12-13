import Darwin
import Foundation

/// Runs only fixed official quota/version argv; never a shell, prompt, login, or OAuth request.
enum AntigravityUsageCommand {
    struct Output: Sendable {
        let data: Data
        let status: Int32
    }

    /// Query a supported official CLI in the background. Missing/old versions fail closed;
    /// no legacy print-mode fallback can accidentally start a model turn.
    static func query() async throws -> AntigravityCLIReport {
        try await query(executable: CLIBrowserLoginService.executableURL(named: "agy"))
    }

    /// Explicit executable injection isolates command/timeout tests from installed providers.
    static func query(executable: URL?) async throws -> AntigravityCLIReport {
        guard let executable else {
            throw GoogleUsageError.cliMissing
        }
        let task = Task.detached(priority: .utility) {
            let version = try run(executable: executable, arguments: ["--version"], timeout: 3)
            guard version.status == 0,
                supportsUsage(String(decoding: version.data, as: UTF8.self))
            else { throw GoogleUsageError.cliOutdated }
            let output = try run(
                executable: executable, arguments: ["usage", "--json"], timeout: 15)
            guard output.status == 0 else { throw GoogleUsageError.commandFailed }
            return try AntigravityUsageParser.parseCLI(output.data, sampledAt: Date())
        }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    /// Recognize release versions >= 1.5.22. Unknown/non-release output is not capability evidence.
    static func supportsUsage(_ raw: String) -> Bool {
        let parts = raw.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ".")
        guard parts.count == 3, let major = Int(parts[0]), let minor = Int(parts[1]),
            let patch = Int(parts[2]), major >= 0, minor >= 0, patch >= 0
        else { return false }
        return major > 1 || (major == 1 && (minor > 5 || (minor == 5 && patch >= 22)))
    }

    /// Execute safe argv with closed stdin, discarded stderr and bounded in-memory stdout.
    /// Uses an empty temporary working directory, no TTY/browser, and a monotonic deadline.
    /// Normal exit, timeout, overflow and cancellation clean up only the atomically isolated process group.
    /// Tests supply synthetic executables; callers never pass account names or credentials in argv.
    static func run(executable: URL, arguments: [String], timeout: TimeInterval) throws -> Output {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            "AISwitcher-quota-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: directory) }
        var environment = CLIBrowserLoginService.processEnvironment(
            executableURL: executable, inherited: ProcessInfo.processInfo.environment)
        environment["CI"] = "1"
        environment["TERM"] = "dumb"
        environment["NO_COLOR"] = "1"
        environment["BROWSER"] = "/usr/bin/false"
        try Task.checkCancellation()
        let process = try OwnedQuotaProcess(
            executable: executable, arguments: arguments,
            directory: directory, environment: environment)
        let descriptor = process.outputDescriptor
        defer { process.finish() }
        let started = ProcessInfo.processInfo.systemUptime
        var output = Data()
        var buffer = [UInt8](repeating: 0, count: 8192)
        while true {
            try Task.checkCancellation()
            let count = Darwin.read(descriptor, &buffer, buffer.count)
            if count > 0 {
                guard output.count + count <= 1_048_576 else {
                    throw GoogleUsageError.invalidResponse
                }
                output.append(contentsOf: buffer.prefix(count))
            } else if let status = try process.exitStatus() {
                return Output(data: output, status: status)
            } else if count < 0 && errno != EAGAIN && errno != EINTR {
                throw GoogleUsageError.commandFailed
            }
            if ProcessInfo.processInfo.systemUptime - started >= timeout {
                throw GoogleUsageError.timedOut
            }
            if count <= 0 { usleep(10_000) }
        }
    }
}

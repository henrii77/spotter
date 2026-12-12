import Darwin
import Foundation

public enum ScriptRunner {
    public struct Failure: Error {
        public let message: String
        public var stderr = ""
    }

    public static func run(_ script: ScriptCommand, query: String) async -> Result<String, Failure> {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: execute(script, query: query, shell: loginShell(),
                                                      home: FileManager.default.homeDirectoryForCurrentUser))
            }
        }
    }

    static func execute(_ script: ScriptCommand, query: String, shell: String, home: URL,
                        environment inherited: [String: String] = ProcessInfo.processInfo.environment) -> Result<String, Failure> {
        guard !query.contains("\0") else { return .failure(Failure(message: "Text contains a null character")) }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: shell)
        var environment = inherited
        environment["RAYMARCH_QUERY"] = query
        if let path = script.executablePath { environment["RAYMARCH_SCRIPT_PATH"] = path }
        let path = script.cwd.map { ($0 as NSString).expandingTildeInPath }
        process.currentDirectoryURL = path.map {
            $0.hasPrefix("/") ? URL(fileURLWithPath: $0, isDirectory: true) : home.appendingPathComponent($0, isDirectory: true)
        } ?? home
        process.standardInput = FileHandle.nullDevice

        switch (shell as NSString).lastPathComponent {
        case "fish":
            // Load fish's login environment and use a shell that supports $1.
            process.arguments = ["-lc", "exec /bin/sh -c \"$argv[1]\" raymarch \"$argv[2]\"", script.shellCommand, query]
        case "csh", "tcsh":
            // These shells take -l on its own. Give the login shell a single command on stdin.
            environment["RAYMARCH_SCRIPT_COMMAND"] = script.shellCommand
            let input = Pipe()
            input.fileHandleForWriting.write(Data("exec /bin/sh -c \"$RAYMARCH_SCRIPT_COMMAND\" raymarch \"$RAYMARCH_QUERY\" < /dev/null\n".utf8))
            input.fileHandleForWriting.closeFile()
            process.standardInput = input
            process.arguments = ["-l"]
        default:
            process.arguments = ["-lc", script.shellCommand, "raymarch", query]
        }
        process.environment = environment

        do {
            let stdout = script.output == .silent ? nil : try Capture()
            let stderr = try Capture()
            process.standardOutput = stdout?.writer ?? FileHandle.nullDevice
            process.standardError = stderr.writer
            let exited = DispatchSemaphore(value: 0)
            process.terminationHandler = { _ in exited.signal() }
            try process.run()

            let timedOut = exited.wait(timeout: .now() + script.timeout) == .timedOut
            if timedOut {
                // Foundation gives the child its own process group on macOS. Stop its pipelines too.
                let pid = process.processIdentifier
                if kill(-pid, SIGKILL) != 0, process.isRunning { kill(pid, SIGKILL) }
                process.waitUntilExit()
            }

            if timedOut || process.terminationStatus != 0 {
                let message = timedOut ? "Timed out after \(script.timeout.formatted()) seconds"
                    : process.terminationReason == .uncaughtSignal ? "Stopped by signal \(process.terminationStatus)"
                    : "Exit status \(process.terminationStatus)"
                return .failure(Failure(message: message, stderr: (try? stderr.text(tail: 4096)) ?? ""))
            }
            return .success(try stdout?.text() ?? "")
        } catch {
            return .failure(Failure(message: error.localizedDescription))
        }
    }

    public static func outputLines(_ text: String) -> [String] {
        guard !text.isEmpty else { return [] }
        var lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        if lines.last?.isEmpty == true { lines.removeLast() }
        return lines.map(String.init)
    }

    private static func loginShell() -> String {
        var entry = passwd()
        var result: UnsafeMutablePointer<passwd>?
        var buffer = [CChar](repeating: 0, count: 16_384)
        let shell = buffer.withUnsafeMutableBufferPointer { buffer -> String? in
            guard getpwuid_r(getuid(), &entry, buffer.baseAddress, buffer.count, &result) == 0,
                  result != nil, let shell = entry.pw_shell, shell.pointee != 0 else { return nil }
            return String(cString: shell)
        }
        return shell ?? ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/sh"
    }

    /// Separate file offsets let us read the output at exit even if a background job inherited
    /// stdout or stderr. Unlink the file before starting the script so it never leaves a temp file.
    private struct Capture {
        let writer: FileHandle
        let reader: FileHandle

        init() throws {
            var template = Array(FileManager.default.temporaryDirectory.appendingPathComponent("raymarch-script.XXXXXX").path.utf8CString)
            let fd = mkstemp(&template)
            guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            writer = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            defer { unlink(template) }
            let readFD = open(template, O_RDONLY | O_CLOEXEC)
            guard readFD >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            reader = FileHandle(fileDescriptor: readFD, closeOnDealloc: true)
            _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        }

        func text(tail: UInt64? = nil) throws -> String {
            let size = try reader.seekToEnd()
            let count = min(size, tail ?? size)
            try reader.seek(toOffset: size - count)
            return String(decoding: try reader.read(upToCount: Int(count)) ?? Data(), as: UTF8.self)
        }
    }
}

import Foundation

/// The result of running a short command like `adb devices`.
struct ProcessResult {
    let exitCode: Int32
    let stdout: String
    let stderr: String
    let timedOut: Bool

    var succeeded: Bool { exitCode == 0 && !timedOut }
    /// stdout + stderr together, handy for "Show details".
    var combinedOutput: String {
        [stdout, stderr].filter { !$0.isEmpty }.joined(separator: "\n")
    }
}

/// A thread-safe byte buffer that keeps only the newest `limit` bytes.
/// Used to collect program output in memory (never written to disk).
final class OutputBuffer: @unchecked Sendable {
    private var data = Data()
    private let lock = NSLock()
    private let limit: Int

    init(limit: Int = 64 * 1024) { self.limit = limit }

    func append(_ chunk: Data) {
        lock.lock(); defer { lock.unlock() }
        data.append(chunk)
        // A fresh copy, now and then: `removeFirst` would keep everything that was ever added in memory.
        if data.count > 2 * limit { data = Data(data.suffix(limit)) }
    }

    var text: String {
        lock.lock(); defer { lock.unlock() }
        return String(decoding: data.suffix(limit), as: UTF8.self)
    }
}

/// Runs programs SAFELY:
///  - explicit executable URL + an arguments array (no shell, so no command injection),
///  - a small, controlled set of environment variables,
///  - a timeout so a stuck command can't hang the app.
enum ProcessRunner {

    /// Environment passed to adb/scrcpy. We copy only what they need.
    /// HOME matters: adb keeps its pairing key in ~/.android, so without it
    /// the phone would ask you to "Allow USB debugging" again.
    static func safeEnvironment(adbPath: String?) -> [String: String] {
        let current = ProcessInfo.processInfo.environment
        var env: [String: String] = [:]
        for key in ["HOME", "USER", "LOGNAME", "TMPDIR", "LANG"] {
            if let value = current[key] { env[key] = value }
        }
        // Fixed, trusted PATH (not the user's PATH). Homebrew's folder, which any program of this user can
        // write to, only while its scrcpy is the one in use.
        env["PATH"] = (ToolLocator.usesBuiltInScrcpy ? "" : "/opt/homebrew/bin:") + "/usr/bin:/bin"
        // Tell scrcpy exactly which adb to use.
        if let adbPath { env["ADB"] = adbPath }
        // The scrcpy inside the app needs to know where its own files are.
        env.merge(ToolLocator.builtInEnvironment) { _, builtIn in builtIn }
        return env
    }

    /// Async wrapper so the UI never freezes while a command runs.
    static func run(_ executable: URL, _ arguments: [String],
                    environment: [String: String], timeout: TimeInterval = 15,
                    outputLimit: Int = 64 * 1024, standardOutput: FileHandle? = nil) async -> ProcessResult {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let result = runBlocking(executable, arguments, environment: environment, timeout: timeout,
                                         outputLimit: outputLimit, standardOutput: standardOutput)
                continuation.resume(returning: result)
            }
        }
    }

    /// Runs a command and waits for it (used on a background thread, or at quit time).
    /// - outputLimit: how much output to keep (the newest bytes). Raise it for long lists.
    /// - onStart: called with the running process, so a long copy can be cancelled.
    /// - standardOutput: an open file to write the program's output into (a screenshot), instead
    ///   of keeping it in memory. `stdout` of the result is then empty.
    static func runBlocking(_ executable: URL, _ arguments: [String],
                            environment: [String: String], timeout: TimeInterval,
                            outputLimit: Int = 64 * 1024,
                            standardOutput: FileHandle? = nil,
                            onStart: ((Process) -> Void)? = nil) -> ProcessResult {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.environment = environment
        process.standardInput = FileHandle.nullDevice

        let outPipe = Pipe(), errPipe = Pipe()
        process.standardOutput = standardOutput ?? outPipe
        process.standardError = errPipe

        // Read output as it arrives (so a chatty command can't fill the pipe and stall).
        let outBuffer = OutputBuffer(limit: outputLimit), errBuffer = OutputBuffer()
        var readers = [PipeReader(errPipe.fileHandleForReading, into: errBuffer)]
        if standardOutput == nil { readers.append(PipeReader(outPipe.fileHandleForReading, into: outBuffer)) }

        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }

        do {
            try process.run()
        } catch {
            for reader in readers { reader.finish() }
            return ProcessResult(exitCode: -1, stdout: "",
                                 stderr: "Could not start \(executable.lastPathComponent): \(error.localizedDescription)",
                                 timedOut: false)
        }
        onStart?(process)

        var timedOut = false
        if finished.wait(timeout: .now() + timeout) == .timedOut {
            timedOut = true
            process.terminate()                                  // polite SIGTERM
            if finished.wait(timeout: .now() + 2) == .timedOut { // still alive? force it
                kill(process.processIdentifier, SIGKILL)
                finished.wait()
            }
        }

        // Collect whatever output is still sitting in the pipes. We don't wait for their end,
        // because a background helper (the adb server) may keep the pipe open after the
        // command itself has exited.
        for reader in readers { reader.finish() }

        return ProcessResult(exitCode: process.terminationStatus,
                             stdout: outBuffer.text.trimmingCharacters(in: .whitespacesAndNewlines),
                             stderr: errBuffer.text.trimmingCharacters(in: .whitespacesAndNewlines),
                             timedOut: timedOut)
    }
}

/// Reads what a program prints, as it arrives. All reading happens on one queue, so the last look for output
/// can't meet a read that is still under way: that would lose or mix up words, or end the app.
private final class PipeReader: @unchecked Sendable {
    private let handle: FileHandle
    private let buffer: OutputBuffer
    private let queue = DispatchQueue(label: "phonemirror.output", qos: .userInitiated)
    private let source: DispatchSourceRead

    init(_ handle: FileHandle, into buffer: OutputBuffer) {
        self.handle = handle
        self.buffer = buffer
        let fd = handle.fileDescriptor
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK) // read() never waits
        source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [self] in
            if !readAvailable() { source.cancel() }
        }
        // Closed as soon as nobody reads it any more: a program may only have so many files open at once.
        source.setCancelHandler { [self] in try? handle.close() }
        source.resume()
    }

    /// The program has ended: takes what is still waiting, and stops.
    func finish() {
        queue.sync {
            if !source.isCancelled { _ = readAvailable() }
            source.cancel()
        }
    }

    /// Reads everything that is waiting. Returns false once the other end is closed.
    private func readAvailable() -> Bool {
        var chunk = [UInt8](repeating: 0, count: 16 * 1024)
        while true {
            let count = read(handle.fileDescriptor, &chunk, chunk.count)
            let problem = errno
            if count > 0 {
                buffer.append(Data(chunk[0..<count]))
            } else if count == 0 || (problem != EINTR && problem != EAGAIN) {
                return false
            } else if problem == EAGAIN {
                return true
            }
        }
    }
}

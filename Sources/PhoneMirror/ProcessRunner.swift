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
    /// - onStart: called with the running program, so a long copy can be cancelled.
    /// - standardOutput: an open file to write the program's output into (a screenshot), instead
    ///   of keeping it in memory. `stdout` of the result is then empty.
    static func runBlocking(_ executable: URL, _ arguments: [String],
                            environment: [String: String], timeout: TimeInterval,
                            outputLimit: Int = 64 * 1024,
                            standardOutput: FileHandle? = nil,
                            onStart: ((RunningProgram) -> Void)? = nil) -> ProcessResult {
        let outPipe = Pipe(), errPipe = Pipe()

        // Read output as it arrives (so a chatty command can't fill the pipe and stall).
        let outBuffer = OutputBuffer(limit: outputLimit), errBuffer = OutputBuffer()
        var readers = [PipeReader(errPipe.fileHandleForReading, into: errBuffer)]
        if standardOutput == nil { readers.append(PipeReader(outPipe.fileHandleForReading, into: outBuffer)) }

        let started = Result {
            try RunningProgram(executable, arguments, environment: environment,
                               output: standardOutput ?? outPipe.fileHandleForWriting, errors: errPipe.fileHandleForWriting)
        }
        // The program has its own copies now. Ours have to go, or the pipes never end.
        try? outPipe.fileHandleForWriting.close()
        try? errPipe.fileHandleForWriting.close()

        let program: RunningProgram
        switch started {
        case .success(let running): program = running
        case .failure(let error):
            for reader in readers { reader.finish() }
            return ProcessResult(exitCode: -1, stdout: "",
                                 stderr: "Could not start \(executable.lastPathComponent): \(error.localizedDescription)",
                                 timedOut: false)
        }
        onStart?(program)

        var timedOut = false
        if !program.wait(timeout) {
            timedOut = true
            program.terminate()           // polite SIGTERM
            if !program.wait(2) {         // still alive? force it
                program.forceQuit()
                while !program.wait(60) {}
            }
        }

        // Collect whatever output is still sitting in the pipes. We don't wait for their end,
        // because a background helper (the adb server) may keep the pipe open after the
        // command itself has exited.
        for reader in readers { reader.finish() }

        return ProcessResult(exitCode: program.exitCode,
                             stdout: outBuffer.text.trimmingCharacters(in: .whitespacesAndNewlines),
                             stderr: errBuffer.text.trimmingCharacters(in: .whitespacesAndNewlines),
                             timedOut: timedOut)
    }
}

/// A program that `ProcessRunner` has started.
///
/// Foundation's `Process` can't be used for adb: it takes letters like "é", "ü", "й" or "한" in the arguments apart
/// (the way old Mac disks wrote file names), and a phone doesn't find "café" under the other spelling. `posix_spawn`
/// passes every byte on as it is. Just like `Process` it needs no shell, and the program gets the three standard
/// files and no other open file of this app.
final class RunningProgram: @unchecked Sendable {
    private let pid: pid_t
    private let lock = NSLock()
    private var status: Int32?

    fileprivate init(_ executable: URL, _ arguments: [String], environment: [String: String],
                     output: FileHandle, errors: FileHandle) throws {
        func check(_ code: Int32) throws {
            if code != 0 { throw NSError(domain: NSPOSIXErrorDomain, code: Int(code)) }
        }
        let words = [executable.path] + arguments, settings = environment.map { "\($0.key)=\($0.value)" }
        // A zero byte would silently cut a word short.
        guard executable.isFileURL, !(words + settings).contains(where: { $0.utf8.contains(0) }) else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(EINVAL))
        }

        var files: posix_spawn_file_actions_t?
        try check(posix_spawn_file_actions_init(&files))
        defer { posix_spawn_file_actions_destroy(&files) }
        try check(posix_spawn_file_actions_addopen(&files, 0, "/dev/null", O_RDONLY, 0))
        try check(posix_spawn_file_actions_adddup2(&files, output.fileDescriptor, 1))
        try check(posix_spawn_file_actions_adddup2(&files, errors.fileDescriptor, 2))

        var how: posix_spawnattr_t?
        try check(posix_spawnattr_init(&how))
        defer { posix_spawnattr_destroy(&how) }
        // No other open file, a group of its own (as `Process` does it), and no signal blocked or ignored.
        try check(posix_spawnattr_setflags(&how, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETPGROUP
                                                       | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF)))
        try check(posix_spawnattr_setpgroup(&how, 0))
        var none = sigset_t(), all = sigset_t()
        sigemptyset(&none)
        sigfillset(&all)
        sigdelset(&all, SIGKILL)
        sigdelset(&all, SIGSTOP)
        try check(posix_spawnattr_setsigmask(&how, &none))
        try check(posix_spawnattr_setsigdefault(&how, &all))

        var argv: [UnsafeMutablePointer<CChar>?] = words.map { strdup($0) } + [nil]
        var envp: [UnsafeMutablePointer<CChar>?] = settings.map { strdup($0) } + [nil]
        defer { for word in argv + envp { free(word) } }
        guard !argv.dropLast().contains(nil), !envp.dropLast().contains(nil) else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(ENOMEM))
        }
        var started: pid_t = 0
        try check(posix_spawn(&started, words[0], &files, &how, &argv, &envp))
        pid = started
    }

    var isRunning: Bool { lock.withLock { status == nil } }

    /// 0 when it went well. For a program that was ended from outside: the number of the signal.
    fileprivate var exitCode: Int32 {
        let status = lock.withLock { self.status } ?? -1
        return status & 0x7F == 0 ? (status >> 8) & 0xFF : status & 0x7F
    }

    /// Asks the program to end.
    func terminate() { send(SIGTERM) }
    fileprivate func forceQuit() { send(SIGKILL) }

    /// Only while it hasn't been collected: afterwards the number may belong to somebody else's program.
    private func send(_ signal: Int32) {
        lock.withLock { if status == nil { _ = kill(pid, signal) } }
    }

    /// Waits until the program has ended, but not longer than this. Only for the thread that started it.
    fileprivate func wait(_ seconds: TimeInterval) -> Bool {
        let deadline = DispatchTime.now().uptimeNanoseconds + UInt64(min(max(seconds, 0), 1_000_000) * 1e9)
        let queue = kqueue()
        defer { if queue >= 0 { close(queue) } }
        var end = kevent(ident: UInt(pid), filter: Int16(EVFILT_PROC), flags: UInt16(EV_ADD | EV_ONESHOT),
                         fflags: NOTE_EXIT, data: 0, udata: nil)
        // It can't be watched any more when it has just ended; then it can be collected at once.
        var watched = queue >= 0 && kevent(queue, &end, 1, nil, 0, nil) == 0
        while !collect() {
            let now = DispatchTime.now().uptimeNanoseconds
            guard now < deadline else { return false }
            // Looked at again every now and then in any case: nothing here may wait for ever.
            let pause = min(deadline - now, watched ? 1_000_000_000 : 2_000_000)
            var limit = timespec(tv_sec: Int(pause / 1_000_000_000), tv_nsec: Int(pause % 1_000_000_000))
            // The news comes a moment before it can be collected: from then on, look every two milliseconds.
            if watched { watched = kevent(queue, nil, 0, &end, 1, &limit) == 0 } else { nanosleep(&limit, nil) }
        }
        return true
    }

    /// Fetches how it ended, once it has. Without this it would stay behind as a "zombie".
    private func collect() -> Bool {
        lock.withLock {
            if status != nil { return true }
            var result: Int32 = 0
            let answer = waitpid(pid, &result, WNOHANG)
            if answer == pid { status = result } else if answer < 0, errno == ECHILD { status = -1 }
            return status != nil
        }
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
        source.setCancelHandler { try? handle.close() }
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

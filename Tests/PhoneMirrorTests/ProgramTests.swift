import Foundation
import Testing
@testable import PhoneMirror

private let perl = URL(fileURLWithPath: "/usr/bin/perl")
private let shell = URL(fileURLWithPath: "/bin/sh")

/// Runs `work` on a thread of its own, so that waiting for programs doesn't take the threads other tests need.
private func onThread<Value: Sendable>(_ work: @escaping @Sendable () -> Value) async -> Value {
    await withCheckedContinuation { done in Thread { done.resume(returning: work()) }.start() }
}

private func hex(_ text: String) -> String { text.utf8.map { String(format: "%02x", $0) }.joined() }

private final class Box: @unchecked Sendable {
    private let lock = NSLock()
    private var program: RunningProgram?
    func set(_ program: RunningProgram) { lock.withLock { self.program = program } }
    var value: RunningProgram? { lock.withLock { program } }
}

private func openFiles() -> Int { (0..<min(getdtablesize(), 10_240)).filter { fcntl($0, F_GETFD) >= 0 }.count }

/// A phone looks a file up byte for byte. Foundation's `Process` handed "café" over as "cafe" + an accent, so files
/// with such names could not be copied, previewed or sent, and the text of links changed.
@Test func everyArgumentArrivesByteForByte() async {
    let words = ["caf\u{e9}", "cafe\u{301}", "\u{439}\u{451}", "\u{d55c}\u{ae00}.jpg", "\u{fc}\u{df}\u{1e9e}", "\u{212b}\u{fb01}", "👨‍👩‍👧 \u{1f1ee}\u{1f1f3}",
                 "", " two  words ", "a\nb\tc", "'\"\\$HOME `id` $(id) ; & | * ?", "-n", "https://example.com/caf\u{e9}?q=\u{439}#\u{d55c}"]
    let result = await onThread {
        ProcessRunner.runBlocking(perl, ["-e", "print join(',', map { unpack('H*', $_) } @ARGV, $ENV{WORD}), \"\\n\"", "--"] + words,
                                  environment: ["WORD": "\u{e9}=\u{439}"], timeout: 20)
    }
    #expect(result.succeeded && result.stderr.isEmpty)
    #expect(result.stdout == (words + ["\u{e9}=\u{439}"]).map(hex).joined(separator: ","))
}

@Test func aProgramThatCannotStartIsAnError() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("phonemirror-tests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let notAProgram = folder.appendingPathComponent("adb")
    try Data("hello".utf8).write(to: notAProgram)
    for (program, arguments) in [(folder.appendingPathComponent("missing"), []), (notAProgram, []), (folder, []), (shell, ["-c", "echo \0"])] {
        let result = await onThread { ProcessRunner.runBlocking(program, arguments, environment: [:], timeout: 20) { _ in Issue.record("it can’t have started") } }
        #expect(result.exitCode == -1 && !result.succeeded && !result.timedOut && result.stdout.isEmpty)
        #expect(result.stderr.hasPrefix("Could not start \(program.lastPathComponent): "))
    }
}

/// More than any pipe holds, on both sides at the same time, and the program's own answer at the end.
@Test func muchOutputOnBothSidesArrivesWhole() async {
    let script = "$| = 1; for (1..3000) { print STDOUT 'o' x 99, \"\\n\"; print STDERR 'e' x 19, \"\\n\" } exit 7"
    let result = await onThread { ProcessRunner.runBlocking(perl, ["-e", script], environment: [:], timeout: 60, outputLimit: 1 << 20) }
    #expect(result.exitCode == 7 && !result.timedOut)
    #expect(result.stdout == Array(repeating: String(repeating: "o", count: 99), count: 3000).joined(separator: "\n"))
    #expect(result.stderr == Array(repeating: String(repeating: "e", count: 19), count: 3000).joined(separator: "\n"))
}

@Test func aProgramThatTakesTooLongIsEnded() async {
    let clock = ContinuousClock()
    var result = await onThread { ProcessRunner.runBlocking(shell, ["-c", "echo first; exec sleep 60"], environment: [:], timeout: 1) }
    #expect(result.timedOut && !result.succeeded && result.exitCode == SIGTERM && result.stdout == "first")
    // One that doesn't listen to the polite question.
    let start = clock.now
    result = await onThread {
        ProcessRunner.runBlocking(perl, ["-e", "$SIG{TERM} = 'IGNORE'; $| = 1; print 'deaf'; sleep 1 while 1"], environment: [:], timeout: 1)
    }
    #expect(result.timedOut && result.exitCode == SIGKILL && result.stdout == "deaf")
    #expect(clock.now - start < .seconds(30))
}

@Test func aRunningProgramCanBeCancelled() async throws {
    let box = Box()
    async let answer = onThread { ProcessRunner.runBlocking(shell, ["-c", "exec sleep 60"], environment: [:], timeout: 50) { box.set($0) } }
    while box.value == nil { try await Task.sleep(for: .milliseconds(10)) }
    let program = try #require(box.value)
    #expect(program.isRunning)
    program.terminate()
    let result = await answer
    #expect(!result.succeeded && !result.timedOut && result.exitCode == SIGTERM && !program.isRunning)
    program.terminate() // nothing happens any more, whoever has its number by now
}

/// adb leaves its server behind, which keeps the output open.
@Test func aHelperThatKeepsTheOutputOpenDoesNotHoldUpTheAnswer() async {
    let start = ContinuousClock().now
    let result = await onThread { ProcessRunner.runBlocking(shell, ["-c", "sleep 25 & echo started; echo warned >&2"], environment: [:], timeout: 50) }
    #expect(result.succeeded && result.stdout == "started" && result.stderr == "warned")
    #expect(ContinuousClock().now - start < .seconds(15))
}

/// The program gets input, output and errors, and nothing else that this app has open.
@Test func aProgramGetsNoOtherOpenFileOfThisApp() async throws {
    let mine = open("/dev/null", O_RDONLY) // no close-on-exec: another way of starting programs would pass it on
    #expect(mine > 2 && fcntl(mine, F_GETFD) & FD_CLOEXEC == 0)
    defer { close(mine) }
    let script = "my @open = grep { open(my $f, '<&=', $_) ? do { push @keep, $f; 1 } : 0 } 0..300; print \"@open|\", defined(<STDIN>) ? 'text' : 'nothing', '|', $SIG{PIPE} // 'normal'"
    let result = await onThread { ProcessRunner.runBlocking(perl, ["-e", script], environment: [:], timeout: 20) }
    #expect(result.stdout == "0 1 2|nothing|normal")
}

/// The app runs for weeks and asks adb all the time: no file may stay open and no ended program may stay behind.
@Test(.timeLimit(.minutes(3))) func twoHundredProgramsLeaveNothingBehind() async throws {
    let numbers = Numbers(), before = openFiles()
    await onThread {
        for round in 0..<200 {
            let result = ProcessRunner.runBlocking(shell, ["-c", "echo $$"], environment: [:], timeout: 30)
            if let pid = Int32(result.stdout) { numbers.add(pid) }
            if round % 50 == 0 { _ = ProcessRunner.runBlocking(URL(fileURLWithPath: "/missing"), [], environment: [:], timeout: 1) }
        }
    }
    #expect(numbers.all.count == 200)
    // Collected: this app has no child with such a number any more.
    for pid in numbers.all { #expect(waitpid(pid, nil, WNOHANG) == -1 && errno == ECHILD) }
    // Other tests open and close files meanwhile, but one forgotten per program would be 200 more.
    #expect(openFiles() - before < 100)
}

private final class Numbers: @unchecked Sendable {
    private let lock = NSLock()
    private var numbers: [Int32] = []
    func add(_ number: Int32) { lock.withLock { numbers.append(number) } }
    var all: [Int32] { lock.withLock { numbers } }
}

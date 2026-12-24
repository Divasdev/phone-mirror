import Foundation
import Testing
@testable import PhoneMirror

/// Runs `work` on threads of its own, so that programs that are waited for don't take the ones other tests need.
private func onThreads(_ count: Int, _ work: @escaping @Sendable (Int) -> Void) async {
    await withTaskGroup(of: Void.self) { group in
        for index in 0..<count {
            group.addTask {
                await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                    Thread { work(index); done.resume() }.start()
                }
            }
        }
    }
}

private final class Tally: @unchecked Sendable {
    private let lock = NSLock()
    private var words: [String] = []
    func add(_ word: String) { lock.withLock { words.append(word) } }
    var all: [String] { lock.withLock { words } }
}

/// The app asks adb hundreds of questions an hour. Every answer has to arrive whole and in order, also when the
/// program ends in the very moment its last words are being read, and when it leaves a helper behind that keeps
/// its output open, as adb does when it starts its server. That used to be able to end the whole app.
@Test(.timeLimit(.minutes(3))) func everyAnswerArrivesWholeAndInOrder() async throws {
    let script = FileManager.default.temporaryDirectory.appendingPathComponent("phonemirror-tests-\(UUID().uuidString).sh")
    try "#!/bin/sh\nsleep 0.3 &\nexec /usr/bin/seq 1 4000\n".write(to: script, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
    defer { try? FileManager.default.removeItem(at: script) }
    let wrong = Tally(), expected = (1...4000).map(String.init).joined(separator: "\n")
    await onThreads(6) { _ in
        for _ in 0..<250 {
            for (program, arguments) in [(script, []), (URL(fileURLWithPath: "/usr/bin/seq"), ["1", "4000"])] {
                let result = ProcessRunner.runBlocking(program, arguments, environment: [:], timeout: 20)
                if result.stdout != expected { wrong.add("\(result.stdout.utf8.count) bytes, \(result.stderr)") }
            }
        }
    }
    let failed = wrong.all.count
    #expect(failed == 0, "\(Set(wrong.all).sorted().prefix(5).joined(separator: " · "))")
}

@Test func theNewestOutputIsKept() {
    let buffer = OutputBuffer(limit: 1000)
    for number in 1...2000 {
        buffer.append(Data("\(number)\n".utf8))
        if number % 97 == 0 {
            let all = (1...number).map { "\($0)\n" }.joined()
            #expect(buffer.text == String(all.suffix(1000)))
        }
    }
    buffer.append(Data(repeating: 65, count: 5000))
    #expect(buffer.text == String(repeating: "A", count: 1000))
}

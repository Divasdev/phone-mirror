import Foundation
import Testing
@testable import PhoneMirror

// The review of 2026-12-24: input from outside that ended the app, made it stand still, or got past a check.

@Test func aNameOfMillionsOfAccentsIsCutShort() {
    // To Swift one letter with a million accents is ONE character, so counting characters doesn't shorten it.
    let raw = "a" + String(repeating: "\u{301}", count: 1_000_000)
    #expect(QuickShareInbound.cleanLabel(raw, fallback: "").utf8.count <= 1000)
    #expect(QuickShareInbound.cleanLabel(String(repeating: "😀 ", count: 100), fallback: "").count == 60)
}

@Test func noSignInFrontHidesAFileOrAPath() {
    for value in UInt32(0)...0x10FFFF {
        guard let sign = Unicode.Scalar(value) else { continue }
        for raw in ["\(sign).hidden", ".\(sign)hidden", "a/\(sign)../b", "a\(sign)/../\(sign)b"] {
            let name = QuickShareInbound.cleanFileName(raw)
            if name.unicodeScalars.first == "." || !Validation.isSafeFileName(name) {
                Issue.record("U+\(String(value, radix: 16)) \(raw.debugDescription) → \(name.debugDescription)")
            }
        }
        let path = "/sdcard/a\(sign)'\(sign);id"
        if Validation.quotedPhonePath(path) != nil { Issue.record("U+\(String(value, radix: 16)) hides a quote") }
        if Validation.isSafePhonePath("/sdcard/\(sign)/../x"), sign != "/" { Issue.record("U+\(String(value, radix: 16)) hides ..") }
    }
}

@Test func labelsStayOnOneLine() {
    var left: [String] = []
    for value in UInt32(0)...0x10FFFF {
        guard let sign = Unicode.Scalar(value) else { continue }
        let breaks = CharacterSet.newlines.contains(sign) || (0x2060...0x206F).contains(value) || value == 0x61C
        if breaks, QuickShareInbound.cleanLabel("a\(sign)b", fallback: "").unicodeScalars.contains(sign) { left.append(String(value, radix: 16)) }
    }
    #expect(left.isEmpty, "\(left)")
}


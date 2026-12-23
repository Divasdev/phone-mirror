import AppKit
import Vision

/// Reads the words in a picture with macOS's own text recognition (the one behind Live Text). It all happens on
/// this Mac: the picture isn't sent anywhere and isn't kept.
enum TextReader {
    /// One recognised line and where it is: 0…1, counted from the top left corner of the picture.
    struct Line: Equatable {
        var text: String
        var box: CGRect
    }

    /// The languages macOS can read, by their identifiers ("en-US", "ar-SA", "ja-JP", …).
    static let languages: [String] = {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        return (try? request.supportedRecognitionLanguages()) ?? ["en-US"]
    }()

    /// - language: one of `languages`; nil lets macOS find out, which works for one or several languages at once.
    static func read(_ picture: CGImage, language: String?) async throws -> [Line] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        if let language, languages.contains(language) {
            request.recognitionLanguages = [language]
        } else {
            request.automaticallyDetectsLanguage = true
            request.recognitionLanguages = favourites(Locale.preferredLanguages)
        }
        let box = Work(request: request, picture: picture)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(with: Result {
                        try VNImageRequestHandler(cgImage: box.picture).perform([box.request])
                        return (box.request.results ?? []).compactMap { found in
                            found.topCandidates(1).first.map {
                                Line(text: $0.string, box: CGRect(x: found.boundingBox.minX, y: 1 - found.boundingBox.maxY,
                                                                  width: found.boundingBox.width, height: found.boundingBox.height))
                            }
                        }
                    })
                }
            }
        } onCancel: { box.request.cancel() }
    }

    private struct Work: @unchecked Sendable { // the request may be cancelled from anywhere
        let request: VNRecognizeTextRequest
        let picture: CGImage
    }

    /// The Mac's own languages first, then all others macOS can read.
    static func favourites(_ preferred: [String]) -> [String] {
        let first = preferred.compactMap { wanted -> String? in
            let language = Locale.Language(identifier: wanted)
            return languages.first { $0 == wanted }
                ?? languages.first { known in
                    let other = Locale.Language(identifier: known)
                    return other.languageCode == language.languageCode && other.script == language.script
                }
        }
        var seen = Set<String>()
        return (first + languages).filter { seen.insert($0).inserted }
    }

    static func name(of language: String) -> String { Locale.current.localizedString(forIdentifier: language) ?? language }

    /// The marked part of a picture. nil when it is too small to hold anything.
    static func crop(_ picture: CGImage, to area: CGRect) -> CGImage? {
        let size = CGSize(width: picture.width, height: picture.height)
        let part = CGRect(x: area.minX * size.width, y: area.minY * size.height, width: area.width * size.width, height: area.height * size.height)
            .integral.intersection(CGRect(origin: .zero, size: size))
        return part.width >= 4 && part.height >= 4 ? picture.cropping(to: part) : nil
    }

    // MARK: From lines to a text

    /// Puts the lines in the order a person reads them: from the top down, and what stands next to each other from
    /// left to right, or from right to left for Arabic and the like. Line breaks are kept, and a wide gap
    /// becomes an empty line.
    /// - shape: the picture's width divided by its height (boxes are fractions of both).
    static func text(_ lines: [Line], shape: CGFloat = 1) -> String {
        let lines = lines.filter { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }.sorted { $0.box.midY < $1.box.midY }
        var rows: [[Line]] = []
        for line in lines {
            if let last = rows.indices.last, let first = rows[last].first, isSameRow(first.box, line.box) { rows[last].append(line) }
            else { rows.append([line]) }
        }
        func middle(_ values: [CGFloat]) -> CGFloat { values.isEmpty ? 0 : values.sorted()[values.count / 2] }
        let height = middle(rows.map { $0.map(\.box.height).max() ?? 0 })
        let centres = rows.map { row in row.map(\.box.midY).reduce(0, +) / CGFloat(row.count) }
        let steps = zip(centres.dropFirst(), centres).map { $0 - $1 }
        let step = steps.count > 2 ? middle(Array(steps)) : .infinity
        var result = ""
        for (index, row) in rows.enumerated() {
            if index > 0 {
                let gap = (row.map(\.box.minY).min() ?? 0) - (rows[index - 1].map(\.box.maxY).max() ?? 0)
                let isWide = gap > height * 0.9 || steps[index - 1] > step * 1.5 && gap > height * 0.3
                result += isWide ? "\n\n" : "\n"
            }
            result += join(row, shape: shape)
        }
        return result
    }

    private static func isSameRow(_ a: CGRect, _ b: CGRect) -> Bool {
        min(a.maxY, b.maxY) - max(a.minY, b.minY) > 0.5 * min(a.height, b.height)
    }

    private static func join(_ row: [Line], shape: CGFloat) -> String {
        let rightToLeft = isRightToLeft(row.map(\.text).joined())
        let ordered = row.sorted { rightToLeft ? $0.box.maxX > $1.box.maxX : $0.box.minX < $1.box.minX }
        var result = ordered.first?.text ?? ""
        for (before, next) in zip(ordered, ordered.dropFirst()) {
            let gap = (rightToLeft ? before.box.minX - next.box.maxX : next.box.minX - before.box.maxX) * shape
            // Chinese and Japanese don't put spaces between words; Vision sometimes ends a line in the middle.
            let together = isCJK(before.text.last) && isCJK(next.text.first) && gap < 0.6 * before.box.height
            result += (together ? "" : " ") + next.text
        }
        return result
    }

    static func isRightToLeft(_ text: String) -> Bool {
        var right = 0, left = 0
        for scalar in text.unicodeScalars where scalar.properties.isAlphabetic {
            switch scalar.value {
            case 0x0590...0x08FF, 0xFB1D...0xFDFF, 0xFE70...0xFEFF: right += 1
            default: left += 1
            }
        }
        return right > left
    }

    private static func isCJK(_ character: Character?) -> Bool {
        guard let value = character?.unicodeScalars.first?.value else { return false }
        switch value { // Chinese characters, kana and their punctuation. Korean does use spaces.
        case 0x3000...0x30FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0xFF00...0xFFEF, 0x20000...0x2FA1F: return true
        default: return false
        }
    }

    // MARK: Links, addresses and numbers

    struct Find: Hashable, Identifiable {
        enum Kind { case link, email, phone }
        let kind: Kind
        let text: String
        var id: Self { self }
        var symbol: String { kind == .link ? "link" : kind == .email ? "envelope" : "phone" }
        var title: String { kind == .link ? "link" : kind == .email ? "email address" : "phone number" }
    }

    /// What can be copied by itself with one click. At most eight, each once.
    static func finds(in text: String) -> [Find] {
        let kinds: NSTextCheckingResult.CheckingType = [.link, .phoneNumber]
        guard let detector = try? NSDataDetector(types: kinds.rawValue) else { return [] }
        var result: [Find] = []
        detector.enumerateMatches(in: text, range: NSRange(text.startIndex..., in: text)) { match, _, stop in
            guard let match, let range = Range(match.range, in: text) else { return }
            let words = String(text[range])
            let find: Find
            if match.resultType == .phoneNumber { find = Find(kind: .phone, text: match.phoneNumber ?? words) }
            else if match.url?.scheme == "mailto" { find = Find(kind: .email, text: words.replacingOccurrences(of: "mailto:", with: "")) }
            else { find = Find(kind: .link, text: words) }
            if !result.contains(find) { result.append(find) }
            if result.count == 8 { stop.pointee = true }
        }
        return result
    }

    // MARK: A black picture

    /// Android leaves out what a protected app shows (banking apps, some video apps, private tabs): the picture has
    /// the status bar perhaps, but is black everywhere else. So is the picture of a phone that sleeps.
    static func isBlack(_ picture: CGImage) -> Bool {
        // The middle of the picture: the status bar and the navigation bar may well be drawn.
        let width = 64, height = 128
        var pixels = [UInt8](repeating: 0, count: width * height)
        let trim = CGFloat(picture.height) * 0.06
        let middle = picture.cropping(to: CGRect(x: 0, y: trim, width: CGFloat(picture.width), height: CGFloat(picture.height) - 2 * trim)) ?? picture
        let drawn = pixels.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.interpolationQuality = .high // every pixel counts a little: a thin line of white words is seen
            context.draw(middle, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return false }
        return !pixels.contains { $0 > 6 }
    }
}

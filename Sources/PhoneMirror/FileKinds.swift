import UniformTypeIdentifiers

/// What kind of file something on the phone is, how a list of files is put in order, and which of them are
/// shown. Plain functions without a window, so that they can be tested.

/// One file or folder together with the folder it is in: enough to fetch it, whatever is on screen by then.
struct PhoneEntry: Identifiable, Hashable {
    let folder: PhoneFolder
    let file: PhoneFile

    /// Its full place on the phone.
    var path: String { folder.path(of: file.name) }
    var id: String { path }
    var item: PhoneItem { PhoneItem(name: file.name, path: path, isFolder: file.isFolder, size: file.size) }

    static func == (a: Self, b: Self) -> Bool { a.file == b.file && a.folder == b.folder }
    func hash(into hasher: inout Hasher) {
        hasher.combine(file.name)
        hasher.combine(file.modified)
    }
}

/// The groups people look for. "Other" holds apps, archives and everything unknown.
enum FileCategory: String, CaseIterable, Identifiable {
    case photos = "Photos", videos = "Videos", audio = "Audio", documents = "Documents", other = "Other"
    var id: Self { self }

    var symbol: String {
        switch self {
        case .photos:    return "photo"
        case .videos:    return "film"
        case .audio:     return "music.note"
        case .documents: return "doc.text"
        case .other:     return "shippingbox"
        }
    }

    /// Endings phones use that macOS doesn't always know.
    private static let byEnding: [String: FileCategory] = [
        "jpg": .photos, "jpeg": .photos, "png": .photos, "webp": .photos, "heic": .photos, "heif": .photos, "gif": .photos,
        "avif": .photos, "dng": .photos,
        "mp4": .videos, "mkv": .videos, "webm": .videos, "3gp": .videos, "3g2": .videos, "mov": .videos, "avi": .videos, "ts": .videos,
        "mp3": .audio, "m4a": .audio, "aac": .audio, "ogg": .audio, "oga": .audio, "opus": .audio, "flac": .audio, "amr": .audio,
        "wav": .audio, "mid": .audio,
        "pdf": .documents, "txt": .documents, "doc": .documents, "docx": .documents, "xls": .documents, "xlsx": .documents,
        "ppt": .documents, "pptx": .documents, "odt": .documents, "ods": .documents, "odp": .documents, "rtf": .documents,
        "csv": .documents, "epub": .documents, "html": .documents, "htm": .documents, "md": .documents, "vcf": .documents, "ics": .documents,
        "apk": .other, "apks": .other, "xapk": .other, "zip": .other, "rar": .other, "7z": .other,
    ]

    static func of(_ file: PhoneFile) -> FileCategory {
        let ending = file.fileExtension
        if let known = byEnding[ending] { return known }
        guard !ending.isEmpty, let type = UTType(filenameExtension: ending) else { return .other }
        if type.conforms(to: .image) { return .photos }
        if type.conforms(to: .audio) { return .audio }
        if type.conforms(to: .audiovisualContent) { return .videos }
        if type.conforms(to: .text) || type.conforms(to: .spreadsheet) || type.conforms(to: .presentation) { return .documents }
        return .other
    }
}

/// How the files are ordered. Folders always come first.
struct FileOrder: Equatable {
    enum Key: String, CaseIterable, Identifiable {
        case name, date, size, kind
        var id: Self { self }
        var title: String {
            switch self {
            case .name: return "Name"
            case .date: return "Date Modified"
            case .size: return "Size"
            case .kind: return "Kind"
            }
        }
        /// The direction people mean when they pick it: A to Z, but the newest and the biggest first.
        var startsAscending: Bool { self == .name || self == .kind }
    }

    var key = Key.date
    var ascending = false

    static func sorted(_ files: [PhoneFile], by order: FileOrder, kindName: (PhoneFile) -> String = PhoneFile.kindName) -> [PhoneFile] {
        func byName(_ a: PhoneFile, _ b: PhoneFile) -> Bool {
            let result = a.name.localizedStandardCompare(b.name)
            return result == .orderedSame ? a.name < b.name : result == .orderedAscending
        }
        // The same kind of file is asked for thousands of times.
        var kinds: [String: String] = [:]
        if order.key == .kind {
            for file in files { kinds[file.fileExtension + (file.isFolder ? "/" : "")] = kindName(file) }
        }
        func kind(_ file: PhoneFile) -> String { kinds[file.fileExtension + (file.isFolder ? "/" : "")] ?? "" }

        return files.sorted { first, second in
            if first.isFolder != second.isFolder { return first.isFolder }
            var result = ComparisonResult.orderedSame
            switch order.key {
            case .name: return order.ascending ? byName(first, second) : byName(second, first)
            case .date: result = first.modified.compare(second.modified)
            case .size:
                // A folder's own size says nothing about what is in it.
                if !first.isFolder, first.size != second.size { result = first.size < second.size ? .orderedAscending : .orderedDescending }
            case .kind: result = kind(first).localizedStandardCompare(kind(second))
            }
            if result == .orderedSame { return byName(first, second) }
            return (result == .orderedAscending) == order.ascending
        }
    }
}

extension PhoneFile {
    /// "PDF document", "JPEG image", in the Mac's language where macOS knows the kind.
    static func kindName(_ file: PhoneFile) -> String {
        if file.isFolder { return "Folder" }
        let ending = file.fileExtension
        if let type = UTType(filenameExtension: ending), !type.identifier.hasPrefix("dyn."), let words = type.localizedDescription {
            return words.prefix(1).uppercased() + words.dropFirst()
        }
        switch ending {
        case "":     return "File"
        case "apk":  return "Android app"
        default:     return ending.uppercased() + " file"
        }
    }

    /// Is this one of the files being looked for? Case and accents don't matter.
    func matches(_ search: String) -> Bool {
        search.isEmpty || name.range(of: search, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]) != nil
    }

    /// The type macOS should take it for when it is dropped somewhere.
    var type: UTType {
        isFolder ? .folder : (UTType(filenameExtension: fileExtension) ?? .data)
    }
}

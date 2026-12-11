import Foundation

enum ReleaseNoteSection: String, CaseIterable, Identifiable {
    case highlights
    case features
    case fixes

    var id: String { rawValue }

    var titleKey: String {
        switch self {
        case .highlights: "notes.highlights"
        case .features: "notes.features"
        case .fixes: "notes.fixes"
        }
    }
}

struct ReleaseNoteSections: Equatable {
    var highlights: [String] = []
    var features: [String] = []
    var fixes: [String] = []

    func lines(for section: ReleaseNoteSection) -> [String] {
        switch section {
        case .highlights: highlights
        case .features: features
        case .fixes: fixes
        }
    }

    /// Sections that have at least one line, in display order.
    var populated: [ReleaseNoteSection] {
        ReleaseNoteSection.allCases.filter { !lines(for: $0).isEmpty }
    }

    var flattened: [String] {
        populated.flatMap { lines(for: $0) }
    }
}

struct ReleaseNote: Equatable, Identifiable {
    var version: String
    var build: Int?
    var date: Date
    var changes: [String: ReleaseNoteSections]

    var id: String {
        let day = Self.dayStamp.string(from: date)
        let hint = changes.values.flatMap(\.flattened).first ?? ""
        return "\(version)-\(build.map(String.init) ?? "none")-\(day)-\(hint)"
    }

    func sections(for languageCode: String) -> ReleaseNoteSections {
        if let exact = changes[languageCode], !exact.flattened.isEmpty {
            return exact
        }
        let prefix = String(languageCode.prefix(2)).lowercased()
        if let match = changes.first(where: { $0.key.lowercased().hasPrefix(prefix) && !$0.value.flattened.isEmpty }) {
            return match.value
        }
        return changes["en"] ?? ReleaseNoteSections()
    }

    func bullets(for languageCode: String) -> [String] {
        sections(for: languageCode).flattened
    }

    var heading: String {
        if let build {
            return "\(version) (\(build))"
        }
        return version
    }

    private static let dayStamp: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()
}

struct ReleaseNotesDocument: Equatable {
    var entries: [ReleaseNote]

    /// File order, newest first. The date is only the label on the row.
    /// From 3 December 2026 each new entry was stamped one day after the previous
    /// one, so those stamps ran ahead of the calendar and must not jump the queue.
    var newestFirst: [ReleaseNote] {
        entries
    }

    static func decode(_ data: Data) throws -> ReleaseNotesDocument {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .formatted(ReleaseNote.dayParser)
        let raw = try decoder.decode(File.self, from: data)
        return ReleaseNotesDocument(entries: raw.entries.map(\.note))
    }

    static func bundled(bundle: Bundle = .main) -> ReleaseNotesDocument {
        guard let url = bundle.url(forResource: "release-notes", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let document = try? decode(data) else {
            return ReleaseNotesDocument(entries: [])
        }
        return document
    }
}

enum ReleaseNotesPrompt {
    static let storageKey = "wakito.lastSeenBuild"

    /// Shows after the installed build changes. The first launch only remembers the build.
    static func shouldShow(currentBuild: String, defaults: UserDefaults) -> Bool {
        let trimmed = currentBuild.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        guard let seen = defaults.string(forKey: storageKey), !seen.isEmpty else { return false }
        return seen != trimmed
    }

    static func markSeen(currentBuild: String, defaults: UserDefaults) {
        let trimmed = currentBuild.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        defaults.set(trimmed, forKey: storageKey)
    }
}

private struct File: Decodable {
    var entries: [RawEntry]
}

private struct RawEntry: Decodable {
    var version: String
    var build: Int?
    var date: Date
    var changes: [String: ReleaseNoteSections]

    var note: ReleaseNote {
        ReleaseNote(version: version, build: build, date: date, changes: changes)
    }
}

extension ReleaseNoteSections: Decodable {
    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let lines = try? container.decode([String].self) {
            highlights = lines
            features = []
            fixes = []
            return
        }
        let object = try container.decode(Keyed.self)
        highlights = object.highlights ?? []
        features = object.features ?? []
        fixes = object.fixes ?? []
    }

    private struct Keyed: Decodable {
        var highlights: [String]?
        var features: [String]?
        var fixes: [String]?
    }
}

private extension ReleaseNote {
    static let dayParser: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()
}

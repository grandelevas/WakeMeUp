import UIKit

final class LibraryStore {
    let url: URL

    init(url: URL) {
        self.url = url
    }

    static func applicationSupportURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let directory = base.appendingPathComponent("WakeMeUp", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appendingPathComponent("library.json")
    }

    /// False after a read that failed. Saves stay off until a later load can see the file,
    /// so an empty in-memory library cannot replace the one on disk.
    private(set) var canPersist = false

    func load(protectedDataAvailable: Bool? = nil) -> LibraryLoadResult {
        let available = protectedDataAvailable ?? UIApplication.shared.isProtectedDataAvailable
        let exists = FileManager.default.fileExists(atPath: url.path)
        let bytes: Data?
        if available && exists {
            bytes = try? Data(contentsOf: url)
        } else {
            bytes = nil
        }
        switch LibraryFileLoad.read(protectedDataAvailable: available, fileExists: exists, bytes: bytes) {
        case .missing:
            canPersist = true
            return .missing
        case .unreadable:
            canPersist = false
            return .unreadable
        case .bytes(let data):
            guard var snapshot = Self.decode(data) else {
                canPersist = false
                return .unreadable
            }
            canPersist = true
            let before = snapshot.library.groups
            snapshot.library.normalizeGroupOrder()
            if snapshot.library.groups != before {
                save(snapshot)
            }
            return .loaded(snapshot)
        }
    }

    func save(_ snapshot: LibrarySnapshot) {
        guard canPersist else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(snapshot) else { return }
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    func readableAlarms() -> [Alarm] {
        if case .loaded(let snapshot) = load() { return snapshot.library.alarms }
        return []
    }

    private static func decode(_ data: Data) -> LibrarySnapshot? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(LibrarySnapshot.self, from: data)
    }
}

enum LibraryLoadResult: Equatable {
    /// The file was read and decoded.
    case loaded(LibrarySnapshot)
    /// There is no file yet. A new install may start empty.
    case missing
    /// The file is there, or protected data is unavailable, and the saved library could not be read.
    case unreadable
}

enum AppConfig {
    static var communityCountURL: String {
        guard let url = Bundle.main.url(forResource: "WakeMeUpConfig", withExtension: "plist"),
              let data = try? Data(contentsOf: url),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let address = plist["CommunityCountURL"] as? String else {
            return ""
        }
        return address.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static var achievementsContentURL: String {
        guard let url = Bundle.main.url(forResource: "WakeMeUpConfig", withExtension: "plist"),
              let data = try? Data(contentsOf: url),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let address = plist["AchievementsContentURL"] as? String else {
            return ""
        }
        return address.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static var cloudKitContainerID: String {
        guard let url = Bundle.main.url(forResource: "WakeMeUpConfig", withExtension: "plist"),
              let data = try? Data(contentsOf: url),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let identifier = plist["CloudKitContainerID"] as? String else {
            return ""
        }
        return identifier.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static var usesCloudKit: Bool {
        let identifier = cloudKitContainerID
        return !identifier.isEmpty && !identifier.hasPrefix("REPLACE")
    }

    /// Debug CI has no iCloud entitlement. Creating CKContainer there traps the test host.
    /// Release and TestFlight use the real container.
    static var activatesCloudKit: Bool {
        #if DEBUG
        false
        #else
        usesCloudKit
        #endif
    }

    static var appGroupID: String {
        "group.\(Bundle.main.bundleIdentifier ?? "com.grandelevas.wakemeup")"
    }
}

enum LaunchConfiguration {
    enum Screen: String {
        case alarms
        case editor
        case groups
        case sharing
        case ringing
        case nap
        case calendar
        case achievements
    }

    static var screen: Screen {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-WakeMeUpScreen"),
              index + 1 < arguments.count else {
            return .alarms
        }
        return Screen(rawValue: arguments[index + 1]) ?? .alarms
    }

    static var seedDemo: Bool {
        ProcessInfo.processInfo.arguments.contains("-WakeMeUpDemo")
    }

    /// Rich sample content for App Store captures. The plain demo flag stays small so UI tests can drag groups.
    static var storeScreenshots: Bool {
        ProcessInfo.processInfo.arguments.contains("-WakeMeUpStore")
    }
}

enum SoundFiles {
    static func previewURL(for soundID: String, customSounds: [CustomSound]) -> URL? {
        if let custom = customSound(soundID, in: customSounds) {
            guard let directory = try? librarySoundsDirectory() else { return nil }
            let url = directory.appendingPathComponent(custom.filename)
            return FileManager.default.fileExists(atPath: url.path) ? url : nil
        }
        return bundledURL(id: DefaultAlarmSound.bundledID(soundID) ?? soundID)
    }

    static func bundledURL(id: String) -> URL? {
        let ext = SoundCatalog.fileExtension(for: id)
        if let url = Bundle.main.url(forResource: id, withExtension: ext) {
            return url
        }
        return Bundle.main.url(forResource: id, withExtension: ext, subdirectory: "Sounds")
    }

    static func librarySoundsDirectory() throws -> URL {
        let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let directory = library.appendingPathComponent("Sounds", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    /// AlarmKit `.named` and `UNNotificationSound` both need the filename,
    /// including its extension, in the app bundle root or in Library/Sounds.
    static func soundFilename(for soundID: String, customSounds: [CustomSound]) -> String {
        if let custom = customSound(soundID, in: customSounds) {
            return custom.filename
        }
        let bundled = DefaultAlarmSound.bundledID(soundID) ?? soundID
        return "\(bundled).\(SoundCatalog.fileExtension(for: bundled))"
    }

    static func alarmKitName(for soundID: String, customSounds: [CustomSound]) -> String {
        ringingFilename(for: soundID, customSounds: customSounds)
    }

    static func notificationName(for soundID: String, customSounds: [CustomSound]) -> String {
        ringingFilename(for: soundID, customSounds: customSounds)
    }

    /// Voice messages are stored as m4a. The alarm plays the CAF copy beside that file.
    private static func ringingFilename(for soundID: String, customSounds: [CustomSound]) -> String {
        if let custom = customSound(soundID, in: customSounds) {
            return VoiceFiles.ringingFilename(stored: custom.filename)
        }
        return soundFilename(for: soundID, customSounds: customSounds)
    }

    /// The library row for this id. Letter case and a leading `custom-` still find the imported file.
    private static func customSound(_ soundID: String, in customSounds: [CustomSound]) -> CustomSound? {
        if let exact = customSounds.first(where: { $0.id == soundID }) { return exact }
        guard let match = DefaultAlarmSound.libraryID(soundID, availableCustomIDs: Set(customSounds.map(\.id))) else {
            return nil
        }
        return customSounds.first { $0.id == match }
    }
}

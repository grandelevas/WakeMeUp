import Foundation

enum AlarmAccessState: Equatable {
    case unknown
    case notDetermined
    case authorized
    case denied
}

enum AlarmSoundChoice: Equatable {
    case named(String)
    case systemDefault
}

enum AlarmKitSoundGuard {
    /// A named file longer than this, or bigger than a short bundled tone, is not given to AlarmKit.
    /// Build 70 wrote a 15-minute, 29 MB file. AlarmKit accepted the name and the alarm never rang.
    static let maximumSeconds: TimeInterval = 30
    static let maximumBytes = 2_000_000

    /// The sound to schedule. A failed or unsafe generated file never replaces the catalog tone.
    static func filename(override: String?, fallback: String, byteCount: Int?, duration: TimeInterval?) -> String {
        guard let override, !override.isEmpty else { return fallback }
        if override.hasPrefix("quiet-") {
            guard let byteCount, (1_000...1_800_000).contains(byteCount),
                  let duration, duration >= 60, duration <= QuietRingPlan.maximumFileSeconds else {
                return fallback
            }
            return override
        }
        if override.hasPrefix("bounded-") { return fallback }
        if let duration, duration > maximumSeconds { return fallback }
        if let byteCount, byteCount > maximumBytes || byteCount <= 0 { return fallback }
        if duration == nil && byteCount == nil { return fallback }
        return override
    }

    /// Scheduling does not wait on sound generation. A thrown generator still leaves the catalog tone.
    static func afterPreparation(_ generated: Result<String, Error>?, catalogName: String, byteCount: Int? = nil, duration: TimeInterval? = nil) -> String {
        switch generated {
        case .success(let name):
            return filename(override: name, fallback: catalogName, byteCount: byteCount, duration: duration)
        case .failure, .none:
            return catalogName
        }
    }
}

struct QuietFileReport: Equatable {
    var name: String
    var byteCount: Int
    var duration: TimeInterval
    var readable: Bool
    var format: String

    var isAcceptable: Bool {
        readable
            && format == "ima4"
            && name.hasPrefix("quiet-")
            && (1_000...1_800_000).contains(byteCount)
            && duration >= 60
            && duration <= QuietRingPlan.maximumFileSeconds
    }
}

enum QuietRingPlan {
    /// One minute of tone, then silence until past the six-minute follow-up, so a loop at the
    /// end of the file does not bring the tone back before that follow-up.
    static let toneSeconds: TimeInterval = 60
    static let maximumFileSeconds: TimeInterval = 7 * 60

    enum Step: Equatable {
        case catalogTone
        case quietFile(String)
        case restoreCatalogTone
    }

    /// The catalog tone is always scheduled first. The quiet file is a second attempt.
    static func steps(experimentOn: Bool, report: QuietFileReport?) -> [Step] {
        var steps: [Step] = [.catalogTone]
        guard experimentOn, let report, report.isAcceptable else { return steps }
        steps.append(.quietFile(report.name))
        return steps
    }

    static func afterQuietAttempt(namedSoundAccepted: Bool) -> Step? {
        namedSoundAccepted ? nil : .restoreCatalogTone
    }

    static func status(fallback: String, scheduled: String, detail: String) -> String {
        "\(scheduled) — \(detail). Fallback \(fallback)."
    }
}

enum QuietRingSetting {
    static let key = "wakito.quietRing"

    /// On so a TestFlight build actually tries the one-minute file. Off forces the build 71 tone.
    static func isEnabled(in defaults: UserDefaults) -> Bool {
        if defaults.object(forKey: key) == nil { return true }
        return defaults.bool(forKey: key)
    }

    static func setEnabled(_ enabled: Bool, in defaults: UserDefaults) {
        defaults.set(enabled, forKey: key)
    }
}

enum QuietRingLog {
    static let key = "wakito.quietRing.last"

    static func record(_ text: String, defaults: UserDefaults = .standard) {
        defaults.set(text, forKey: key)
    }

    static func current(defaults: UserDefaults = .standard) -> String {
        defaults.string(forKey: key) ?? ""
    }
}

enum AlarmSoundResolver {
    /// AlarmKit `.named` only sees the app bundle root and Library/Sounds.
    /// Prefer `classic.wav`. If that file is not there, use the system alarm sound
    /// instead of a notification.
    static func choose(preferredFilename: String, present: Set<String>) -> AlarmSoundChoice {
        let base = (preferredFilename as NSString).deletingPathExtension
        let ext = (preferredFilename as NSString).pathExtension
        var candidates = [preferredFilename]
        if ext.isEmpty {
            candidates.append("\(base).wav")
        } else {
            candidates.append(base)
        }
        if let match = candidates.first(where: { present.contains($0) }) {
            return .named(match)
        }
        return .systemDefault
    }
}

enum AlarmDelivery: Equatable {
    case alarmKit
    case alarmKitSystemSound
    case notificationFallback
    case blocked(String)
}

enum AlarmDeliveryPolicy {
    /// A granted AlarmKit permission never becomes a notification.
    /// Notifications are only for a denied or unavailable AlarmKit.
    static func decide(
        permission: AlarmAccessState,
        alarmKitAvailable: Bool,
        namedSoundError: String?,
        defaultSoundError: String?
    ) -> AlarmDelivery {
        if !alarmKitAvailable || permission == .denied {
            return .notificationFallback
        }
        guard permission == .authorized else {
            return .blocked("Alarm permission has not been granted.")
        }
        if namedSoundError == nil {
            return .alarmKit
        }
        if defaultSoundError == nil {
            return .alarmKitSystemSound
        }
        return .blocked(defaultSoundError ?? namedSoundError ?? "Could not schedule the system alarm.")
    }
}

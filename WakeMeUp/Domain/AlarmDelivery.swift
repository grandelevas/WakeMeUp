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
    /// A 30-second 44,100 Hz 16-bit mono file is about 2.65 MB and does ring. The 29 MB file did not.
    static let maximumBytes = 4_000_000

    /// The sound to schedule. A failed or unsafe generated file never replaces the catalog tone.
    static func filename(override: String?, fallback: String, byteCount: Int?, duration: TimeInterval?) -> String {
        guard let override, !override.isEmpty else { return fallback }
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

/// Build 71 scheduled every normal alarm with a paused screen and no countdown, because
/// speaking the time turned snooze off. `schedule` had already cancelled the alarm.
/// AlarmKit rejects that configuration, so nothing is left to ring.
enum AlarmScheduleShape: Equatable {
    struct Decision: Equatable {
        var hasCountdown: Bool
        /// A paused screen is only valid together with a countdown.
        var includesPaused: Bool
        /// Asking the time must not skip the next schedule.
        var schedulesEvenIfSpeechPaused: Bool
    }

    static func decide(speakTime: Bool, snoozeEnabled: Bool, countdownLead: TimeInterval?) -> Decision {
        _ = speakTime
        let lead = (countdownLead ?? 0) > 0
        let hasCountdown = lead || snoozeEnabled
        return Decision(
            hasCountdown: hasCountdown,
            includesPaused: hasCountdown,
            schedulesEvenIfSpeechPaused: true
        )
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

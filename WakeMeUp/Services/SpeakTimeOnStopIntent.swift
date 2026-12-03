import AlarmKit
import AppIntents
import AVFoundation
import Foundation
import os

private let speechLog = Logger(subsystem: "com.grandelevas.wakemeup", category: "SpokenTime")

/// The system's Stop button. It ends the alarm and cancels the follow-up. It does not speak.
/// Speaking happens on the other button, which has to bring the app forward so audio can play
/// while the phone is locked.
struct SpeakTimeOnStopIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Stop alarm"
    static var description = IntentDescription("Stops the alarm and cancels the next ring.")
    static var openAppWhenRun: Bool = false

    @Parameter(title: "Alarm ID")
    var alarmID: String

    init() { alarmID = "" }

    init(alarmID: String) { self.alarmID = alarmID }

    func perform() async throws -> some IntentResult {
        if let identifier = UUID(uuidString: alarmID) {
            await MainActor.run { AlarmManagerBridge.cancelRepeats(of: identifier) }
            if let model = await MainActor.run(body: { AppRuntime.model }) {
                await model.dismissAlarmFromSystem(identifier)
            }
        }
        return .result()
    }
}

/// First action on the lock screen. Pauses the tone, says the time, and leaves the alarm in place.
/// `openAppWhenRun` is true because a locked phone silences app audio until this process is in front.
struct AskTimeIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "What time is it?"
    static var description = IntentDescription("Says the time and leaves the alarm on.")
    static var openAppWhenRun: Bool = true

    @Parameter(title: "Alarm ID")
    var alarmID: String

    init() { alarmID = "" }

    init(alarmID: String) { self.alarmID = alarmID }

    func perform() async throws -> some IntentResult {
        if let identifier = UUID(uuidString: alarmID) {
            await MainActor.run {
                AlarmManagerBridge.pauseForTime(identifier)
                AppRuntime.model?.pauseRingingForTime(identifier)
            }
        }
        try? await Task.sleep(for: .milliseconds(400))
        await SpokenTimeSpeaker.speakCurrentTimeIfEnabled()
        return .result()
    }
}

enum AlarmManagerBridge {
    @MainActor
    static func cancelRepeats(of identifier: UUID) {
        let parent = SpokenTimeFamily.parent(of: identifier) ?? identifier
        try? AlarmManager.shared.stop(id: identifier)
        if parent != identifier { try? AlarmManager.shared.stop(id: parent) }
        RepeatSuppression.record(parent)
        var extras = AlarmKitRoster.chainIDs(parent: parent)
        extras.insert(RepeatFollowUp.id(parent: parent))
        extras.formUnion(SpokenTimeFamily.companions(of: parent))
        for id in extras {
            try? AlarmManager.shared.stop(id: id)
            try? AlarmManager.shared.cancel(id: id)
        }
        var map = SpokenTimeFamily.load()
        map[parent] = nil
        SpokenTimeFamily.save(map)
        RepeatFollowUpPlan.clear(parent: parent)
        AskTimePause.clear(parent)
    }

    @MainActor
    static func pauseForTime(_ identifier: UUID) {
        let parent = SpokenTimeFamily.parent(of: identifier) ?? identifier
        AskTimePause.mark(parent)
        try? AlarmManager.shared.pause(id: identifier)
        if parent != identifier {
            try? AlarmManager.shared.pause(id: parent)
        }
    }
}

enum AskTimeSpeech {
    /// The time button brings Wakito forward. A locked phone does not play app speech otherwise.
    static let bringsAppForward = true
    static let activatesSessionBeforeSpeaking = true
    static let leavesTonePaused = true
    static let sessionCategory = AVAudioSession.Category.playback
    static let sessionMode = AVAudioSession.Mode.spokenAudio

    enum Step: Equatable {
        case pauseTone
        case speak
        case stayPaused
    }

    /// Pause first, say the time once, and do not start the tone again.
    static func steps(enabled: Bool, secondsSinceLastSpeech: TimeInterval) -> [Step] {
        var steps: [Step] = [.pauseTone]
        if DismissSpeech.shouldSpeak(enabled: enabled, action: .askTime), secondsSinceLastSpeech >= 3 {
            steps.append(.speak)
        }
        steps.append(.stayPaused)
        return steps
    }

    static func languageCode(preferredLocalizations: [String]) -> String {
        preferredLocalizations.first.map { String($0.prefix(2)).lowercased() } ?? "en"
    }
}

enum DismissSpeech {
    enum Action: Equatable { case askTime, stop, snooze }
    /// The time is spoken from the first button. Stop and snooze stay quiet.
    static func shouldSpeak(enabled: Bool, action: Action) -> Bool {
        enabled && action == .askTime
    }
}

enum SpokenTimeSpeaker {
    private static let lock = NSLock()
    private static var active: TimeAnnouncer?
    private static var lastSpoken = Date.distantPast

    static func speakCurrentTimeIfEnabled(now: Date = .now, defaults: UserDefaults = .standard) async {
        guard DismissSpeech.shouldSpeak(enabled: SpeakTimeSetting.isEnabled(in: defaults), action: .askTime) else { return }
        guard !LaunchConfiguration.seedDemo else { return }
        lock.lock()
        if now.timeIntervalSince(lastSpoken) < 3 {
            lock.unlock()
            return
        }
        lastSpoken = now
        lock.unlock()
        let code = AskTimeSpeech.languageCode(preferredLocalizations: Bundle.main.preferredLocalizations)
        let phrase = SpokenTimePlan.currentPhrase(at: now, languageCode: code, calendar: .current)
        await speak(phrase, languageCode: code)
    }

    static func speak(_ phrase: String, languageCode: String) async {
        let announcer = TimeAnnouncer()
        lock.lock()
        active = announcer
        lock.unlock()
        await announcer.speak(phrase, languageCode: languageCode)
        lock.lock()
        if active === announcer { active = nil }
        lock.unlock()
    }
}

private final class TimeAnnouncer: NSObject, AVSpeechSynthesizerDelegate, @unchecked Sendable {
    private let synthesizer = AVSpeechSynthesizer()
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Never>?
    private var finished = false

    func speak(_ phrase: String, languageCode: String) async {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(AskTimeSpeech.sessionCategory, mode: AskTimeSpeech.sessionMode, options: [])
            try session.setActive(true)
        } catch {
            speechLog.error("audio session failed \(error.localizedDescription, privacy: .public)")
            return
        }
        defer { try? session.setActive(false, options: .notifyOthersOnDeactivation) }
        synthesizer.delegate = self
        let utterance = AVSpeechUtterance(string: phrase)
        utterance.voice = AVSpeechSynthesisVoice(language: SpokenTimePlan.voiceLanguage(languageCode: languageCode))
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            lock.lock()
            self.continuation = continuation
            lock.unlock()
            synthesizer.speak(utterance)
            Task.detached {
                try? await Task.sleep(for: .seconds(8))
                self.finish()
            }
        }
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) { finish() }
    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) { finish() }

    private func finish() {
        lock.lock()
        if finished { lock.unlock(); return }
        finished = true
        let continuation = continuation
        self.continuation = nil
        lock.unlock()
        continuation?.resume()
    }
}

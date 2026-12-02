import AlarmKit
import AppIntents
import AVFoundation
import Foundation
import os

private let speechLog = Logger(subsystem: "com.grandelevas.wakemeup", category: "SpokenTime")

/// AlarmKit runs this from the lock screen or Dynamic Island without opening Wakito.
/// `openAppWhenRun` is false, so the system only launches the app process in the background.
struct SpeakTimeOnStopIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Stop alarm"
    static var description = IntentDescription("Stops the alarm and says the time.")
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
    }
}

enum DismissSpeech {
    enum Action: Equatable { case stop, snooze }
    static func shouldSpeak(enabled: Bool, action: Action) -> Bool {
        enabled && action == .stop
    }
}

enum SpokenTimeSpeaker {
    private static let lock = NSLock()
    private static var active: TimeAnnouncer?
    private static var lastSpoken = Date.distantPast

    static func speakCurrentTimeIfEnabled(now: Date = .now, defaults: UserDefaults = .standard) async {
        guard DismissSpeech.shouldSpeak(enabled: SpeakTimeSetting.isEnabled(in: defaults), action: .stop) else { return }
        guard !LaunchConfiguration.seedDemo else { return }
        lock.lock()
        if now.timeIntervalSince(lastSpoken) < 3 {
            lock.unlock()
            return
        }
        lastSpoken = now
        lock.unlock()
        let code = Locale.current.language.languageCode?.identifier ?? "en"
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
            try session.setCategory(.playback, mode: .spokenAudio, options: [])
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

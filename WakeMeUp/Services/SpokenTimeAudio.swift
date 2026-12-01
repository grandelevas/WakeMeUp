import Foundation

enum SpokenTimeAudio {
    /// Deletes spoken clips left by the old "speak while ringing" schedule. Alarms use their normal tone.
    static func removeStale(in directory: URL, keeping: Set<String>) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        for name in SpokenTimePlan.staleNames(existing: names, keeping: keeping) {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
        }
    }
}

import Foundation
import Combine
import StrandAnalytics
import WhoopProtocol
#if os(watchOS)
import CoreMotion
#endif

// WatchMotionRecorder — streams the Watch's own IMU during a workout, finds sets/reps live, and keeps the
// raw samples so each set can be labelled (the labelled sets are the training data for the exercise model).
// Runs only inside WatchWorkoutSession (the HKWorkoutSession keeps the app alive with the screen off).
// shortcut: 50 Hz CMDeviceMotion, whole-buffer re-analysis every 3 s on a 20 min cap; upgrade to
// CMBatchedSensorManager (200 Hz+) / incremental analysis if rep timing needs finer resolution.

/// A finished set plus the raw samples behind it and the user's label (nil until tagged).
struct LabeledSet: Codable, Identifiable {
    var id = UUID()
    let set: DetectedSet
    var label: String?
    let samples: [RawImuSample]
}

final class WatchMotionRecorder: ObservableObject {
    static let rateHz = 50
    static let maxSamples = rateHz * 60 * 20
    /// Exercises offered in the tagging picker (also the first label set for the classifier).
    static let exercises = ["Push-up", "Pull-up", "Squat", "Bench press", "Curl",
                            "Shoulder press", "Row", "Sit-up", "Other"]

    @Published private(set) var sets: [DetectedSet] = []
    private var buffer: [RawImuSample] = []
    private let queue = DispatchQueue(label: "noop.watch.motion")
    private var lastAnalysis = Date.distantPast
    #if os(watchOS)
    private let motion = CMMotionManager()
    #endif

    func start() {
        #if os(watchOS)
        guard motion.isDeviceMotionAvailable, !motion.isDeviceMotionActive else { return }
        buffer = []; sets = []
        let opQueue = OperationQueue(); opQueue.underlyingQueue = queue
        motion.deviceMotionUpdateInterval = 1.0 / Double(Self.rateHz)
        motion.startDeviceMotionUpdates(to: opQueue) { [weak self] m, _ in
            guard let self, let m else { return }
            // userAcceleration is already gravity-free (g); rotationRate is rad/s -> °/s to match RawImuSample.
            let d = 180.0 / .pi
            self.buffer.append(RawImuSample(ax: m.userAcceleration.x, ay: m.userAcceleration.y, az: m.userAcceleration.z,
                                            gx: m.rotationRate.x * d, gy: m.rotationRate.y * d, gz: m.rotationRate.z * d))
            if self.buffer.count > Self.maxSamples { self.buffer.removeFirst(Self.rateHz * 60) }  // drops oldest minute
            if Date().timeIntervalSince(self.lastAnalysis) > 3 { self.analyze() }
        }
        #endif
    }

    /// Stops sensing and returns the final sets with their raw samples, ready to label.
    func stop() -> [LabeledSet] {
        #if os(watchOS)
        motion.stopDeviceMotionUpdates()
        #endif
        return queue.sync {
            analyze()
            let snapshot = buffer
            return sets.map { LabeledSet(set: $0, label: nil, samples: Array(snapshot[$0.startIndex...min($0.endIndex, snapshot.count - 1)])) }
        }
    }

    private func analyze() {  // always on `queue`
        lastAnalysis = Date()
        let found = StrengthSetDetector.detect(buffer, sampleRateHz: Self.rateHz)
        DispatchQueue.main.async { self.sets = found }
    }
}

enum LabeledSetStore {
    /// Appends a labelled workout to Documents/strength-sets.json. Only sets the user tagged are kept.
    static func save(_ sets: [LabeledSet]) {
        let tagged = sets.filter { $0.label != nil }
        guard !tagged.isEmpty,
              let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        let url = dir.appendingPathComponent("strength-sets.json")
        let old = (try? JSONDecoder().decode([LabeledSet].self, from: Data(contentsOf: url))) ?? []
        if let data = try? JSONEncoder().encode(old + tagged) { try? data.write(to: url, options: .atomic) }
    }
}

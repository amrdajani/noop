import Foundation
import StrandAnalytics
import WhoopProtocol

/// Live rep/set detection from the WHOOP 5/MG raw IMU stream (100 Hz). `Collector.ingest` feeds every
/// frame in; this ignores them unless a session is running. The stream itself is armed by
/// `BLEManager.startGroundTruthRawCapture`. Tagged sets are saved as training data.
// shortcut: 5/MG only (Whoop5RawImu decodes the 1244-byte buffer, not the 4.0's 1917 variant); whole-buffer
// re-analysis every 3 s on a 20 min cap — upgrade to incremental if battery/CPU shows up.
@MainActor
final class StrengthSession: ObservableObject {
    static let shared = StrengthSession()
    static let rateHz = 100
    private static let maxSamples = rateHz * 60 * 20

    @Published private(set) var running = false
    /// 1-s IMU buffers received this session — 0 after a few seconds means the strap isn't streaming.
    @Published private(set) var framesReceived = 0
    /// "type/length: count" for every puffin frame seen while running — shows what the strap actually sends.
    @Published private(set) var frameKinds: [String: Int] = [:]
    @Published private(set) var sets: [DetectedSet] = []
    /// Filled by `stop()`: sets with their raw samples, ready to tag.
    @Published var taggable: [LabeledSet] = []
    private var buffer: [RawImuSample] = []
    private var lastTs = 0
    private var lastAnalysis = Date.distantPast

    func start() { buffer = []; sets = []; taggable = []; lastTs = 0; framesReceived = 0; frameKinds = [:]; running = true }

    func stop() {
        guard running else { return }
        running = false
        sets = StrengthSetDetector.detect(buffer, sampleRateHz: Self.rateHz)
        taggable = sets.map { LabeledSet(set: $0, samples: Array(buffer[$0.startIndex...min($0.endIndex, buffer.count - 1)])) }
    }

    func finishTagging() { StrengthExercises.saveTagged(taggable); taggable = [] }

    /// Called for every raw BLE frame; non-IMU frames and replays (ts not advancing) are dropped.
    func ingest(frame: [UInt8]) {
        guard running else { return }
        if frame.count > 8 { frameKinds["t\(frame[8])/\(frame.count)B", default: 0] += 1 }
        guard let f = Whoop5RawImu.decode(frame), f.baseTs > lastTs else { return }
        lastTs = f.baseTs
        framesReceived += 1
        buffer.append(contentsOf: f.samples)
        if buffer.count > Self.maxSamples { buffer.removeFirst(Self.rateHz * 60) }  // drops oldest minute
        if Date().timeIntervalSince(lastAnalysis) > 3 {
            lastAnalysis = Date()
            sets = StrengthSetDetector.detect(buffer, sampleRateHz: Self.rateHz)
        }
    }
}

import Foundation
import WhoopProtocol

// StrengthSetDetector.swift — rep counting + set segmentation from a raw 6-axis IMU stream (wrist-worn).
//
// Pure and device-agnostic: Apple Watch (CoreMotion) and WHOOP 5/MG both reduce to `RawImuSample` @ rate Hz.
// No ML: reps are peaks of the band-limited dominant-axis accel, sets are bursts of reps split by rest.
// Exercise *identity* is a separate concern (`StrengthExerciseClassifying`); this only finds sets and reps.
// shortcut: wrist signal only — barbell lifts with a still wrist (bench) under-count; upgrade = per-exercise tuning.

/// One detected set: `reps` peaks between `startIndex...endIndex` (sample indices of the input).
public struct DetectedSet: Equatable, Sendable, Codable {
    public let startIndex: Int
    public let endIndex: Int
    public let reps: Int
    /// Mean time between reps, seconds (nil if < 2 reps).
    public let repPeriodS: Double?
    public let dominantAxis: Int   // 0 = x, 1 = y, 2 = z
    /// Peak-to-trough amplitude of the dominant axis, g.
    public let amplitudeG: Double
}

public enum StrengthSetDetector {
    /// Minimum filtered peak-to-trough rise (g) for a rep — rejects idle wrist jitter.
    public static let minRepRiseG = 0.12
    /// Fastest believable rep, seconds.
    public static let minRepSeparationS = 0.6
    /// Rest longer than this closes the set, seconds.
    public static let maxIntraSetGapS = 5.0
    /// A burst with fewer reps than this is not a set (a stray arm swing).
    public static let minRepsPerSet = 3

    public static func detect(_ samples: [RawImuSample], sampleRateHz: Int) -> [DetectedSet] {
        let n = samples.count
        let rate = Double(sampleRateHz)
        guard sampleRateHz > 0, n >= sampleRateHz * 3 else { return [] }

        // Per-axis: smooth (≈ 0.25 s box, kills tremor) then subtract a ≈ 3 s baseline (kills gravity/posture drift).
        let axes: [[Double]] = [samples.map(\.ax), samples.map(\.ay), samples.map(\.az)].map { raw in
            let smooth = boxMean(raw, window: max(1, sampleRateHz / 4))
            let base = boxMean(raw, window: sampleRateHz * 3)
            return zip(smooth, base).map { $0 - $1 }
        }

        // 1-s bins are "active" when any axis swings enough; merge bins across short rests into candidate bursts.
        let bin = sampleRateHz
        var active: [Bool] = []
        var i = 0
        while i + bin <= n {
            let swing = axes.map { a -> Double in
                let w = a[i..<(i + bin)]
                return (w.max() ?? 0) - (w.min() ?? 0)
            }.max() ?? 0
            active.append(swing >= minRepRiseG)
            i += bin
        }
        var bursts: [(Int, Int)] = []          // in bins, inclusive
        var b = 0
        while b < active.count {
            guard active[b] else { b += 1; continue }
            var end = b, gap = 0, j = b + 1
            while j < active.count, gap <= Int(maxIntraSetGapS) {
                if active[j] { end = j; gap = 0 } else { gap += 1 }
                j += 1
            }
            bursts.append((b, end)); b = end + 1
        }

        return bursts.compactMap { (s, e) -> DetectedSet? in
            let lo = s * bin, hi = min(n, (e + 1) * bin)
            // Dominant axis = largest variance inside this burst.
            let axis = (0..<3).max { variance(axes[$0][lo..<hi]) < variance(axes[$1][lo..<hi]) } ?? 0
            let peaks = findPeaks(Array(axes[axis][lo..<hi]), rate: rate)
            guard peaks.count >= minRepsPerSet else { return nil }
            let period = peaks.count >= 2
                ? Double(peaks.last! - peaks.first!) / Double(peaks.count - 1) / rate : nil
            let seg = axes[axis][lo..<hi]
            return DetectedSet(startIndex: lo + peaks.first!, endIndex: lo + peaks.last!, reps: peaks.count,
                               repPeriodS: period, dominantAxis: axis,
                               amplitudeG: (seg.max() ?? 0) - (seg.min() ?? 0))
        }
    }

    /// Local maxima that rose ≥ `minRepRiseG` above the trough since the previous accepted peak (hysteresis),
    /// and sit ≥ `minRepSeparationS` apart.
    static func findPeaks(_ x: [Double], rate: Double) -> [Int] {
        let minSep = Int(minRepSeparationS * rate)
        var peaks: [Int] = []
        var trough = x.first ?? 0
        for i in 1..<max(1, x.count - 1) {
            trough = min(trough, x[i])
            if x[i] >= x[i - 1], x[i] > x[i + 1], x[i] - trough >= minRepRiseG {
                if let p = peaks.last, i - p < minSep {
                    if x[i] > x[p] { peaks[peaks.count - 1] = i }   // same rep, keep the higher crest
                    continue
                }
                peaks.append(i); trough = x[i]
            }
        }
        return peaks
    }

    static func boxMean(_ x: [Double], window: Int) -> [Double] {
        guard window > 1, x.count > 1 else { return x }
        var prefix = [Double](repeating: 0, count: x.count + 1)
        for (i, v) in x.enumerated() { prefix[i + 1] = prefix[i] + v }
        let h = window / 2
        return (0..<x.count).map { i in
            let a = max(0, i - h), c = min(x.count, i + h + 1)
            return (prefix[c] - prefix[a]) / Double(c - a)
        }
    }

    static func variance(_ x: ArraySlice<Double>) -> Double {
        guard !x.isEmpty else { return 0 }
        let m = x.reduce(0, +) / Double(x.count)
        return x.reduce(0) { $0 + ($1 - m) * ($1 - m) } / Double(x.count)
    }
}

/// Maps a detected set to an exercise. Swap the rules stub for a Core ML model once labelled data exists.
public protocol StrengthExerciseClassifying: Sendable {
    func classify(_ set: DetectedSet) -> (name: String, confidence: Double)?
}

/// A finished set plus the raw samples behind it and the user's label (nil until tagged). The labelled
/// sets are the training data for the exercise classifier; shared by the Watch and WHOOP sources.
public struct LabeledSet: Codable, Identifiable, Sendable {
    public var id = UUID()
    public let set: DetectedSet
    public var label: String?
    public let samples: [RawImuSample]
    public init(set: DetectedSet, label: String? = nil, samples: [RawImuSample]) {
        self.set = set; self.label = label; self.samples = samples
    }
}

public enum StrengthExercises {
    public static let all = ["Push-up", "Pull-up", "Squat", "Bench press", "Curl",
                             "Shoulder press", "Row", "Sit-up", "Other"]

    /// Appends tagged sets to `<Documents>/strength-sets.json`; untagged sets are dropped.
    public static func saveTagged(_ sets: [LabeledSet]) {
        let tagged = sets.filter { $0.label != nil }
        guard !tagged.isEmpty,
              let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        let url = dir.appendingPathComponent("strength-sets.json")
        let old = (try? JSONDecoder().decode([LabeledSet].self, from: Data(contentsOf: url))) ?? []
        if let data = try? JSONEncoder().encode(old + tagged) { try? data.write(to: url, options: .atomic) }
    }
}

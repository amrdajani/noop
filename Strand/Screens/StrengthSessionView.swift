import SwiftUI
import StrandAnalytics

/// Strength session on the WHOOP strap: Start arms the raw IMU stream, sets/reps appear live, Stop lets
/// you tag each set (the tags become training data for exercise recognition). WHOOP 5/MG only.
struct StrengthSessionView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var live: LiveState
    @StateObject private var session = StrengthSession.shared

    var body: some View {
        List {
            Section {
                Button(session.running ? "Stop" : "Start strength session") { toggle() }
                    .tint(session.running ? .red : .accentColor)
                    .disabled(!session.running && !live.bonded)   // raw-IMU writes need the bonded link
                Text(live.connected ? "Strap: connected\(live.bonded ? " + paired" : ", pairing…")" : "Strap: disconnected")
                    .font(.footnote).foregroundStyle(live.bonded ? .green : .orange)
                Text("WHOOP 5/MG only. Wear the strap and do your sets; rests over 5 s split sets.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if session.running {
                Section("Live") {
                    Text("\(session.sets.count) sets").font(.headline)
                    Text("IMU: \(session.framesReceived) s received").font(.footnote).foregroundStyle(.secondary)
                    Text("Frames: " + session.frameKinds.sorted { $0.value > $1.value }.prefix(6)
                        .map { "\($0.key)×\($0.value)" }.joined(separator: " "))
                        .font(.caption2).foregroundStyle(.secondary)
                    if let last = session.sets.last { Text("Latest set: \(last.reps) reps") }
                }
            } else if !session.taggable.isEmpty {
                Section("Tag your sets") {
                    ForEach($session.taggable) { $item in
                        Picker("\(item.set.reps) reps", selection: $item.label) {
                            Text("Tag…").tag(String?.none)
                            ForEach(StrengthExercises.all, id: \.self) { Text($0).tag(String?.some($0)) }
                        }
                    }
                    Button("Save tagged sets") { session.finishTagging() }
                }
            }
        }
        .navigationTitle("Strength")
        .onDisappear { if session.running { toggle() } }
    }

    private func toggle() {
        if session.running {
            session.stop()
            Task { await model.ble.stopGroundTruthRawCapture() }
        } else if model.ble.startGroundTruthRawCapture(sessionId: "strength") {
            session.start()
        }
    }
}

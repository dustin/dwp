import DwpFeed
import SwiftUI

// Deleting a run from its page (Edit ▸ Delete…), and Recently deleted on
// the You page: a delete is a queued edit (the deleted field, dwp #175),
// and this phone keeps what it deleted for 30 days (DeletedRun in DwpFeed),
// hidden from its runs at once. Restore sends the edit back, which imports
// the run's upload again on the server: a new run, with its equipment and
// recorded pins, without trims, top speed fixes, activity or pin edits
// made since (Dustin, 2026-12-27: redoing the upload is the undo).
// Android: apps/android/phone/.../DeleteRun.kt.

@MainActor
final class RecentlyDeleted: ObservableObject {
    static let shared = RecentlyDeleted()
    private let key = "deleted-runs"
    @Published private(set) var kept: [DeletedRun]

    init() {
        kept = Walk.defaults.data(forKey: key)
            .flatMap { try? JSONDecoder().decode([DeletedRun].self, from: $0) } ?? []
    }

    /// The ones still kept whose delete didn't come to nothing, newest first.
    var runs: [DeletedRun] {
        let log = EditQueue.shared.log
        return DeletedRun.live(kept, now: Date().timeIntervalSince1970, undone: { log.undone($0) })
    }

    /// The ids this phone keeps out of its runs.
    var hidden: Set<String> { Set(runs.map(\.run)) }

    func delete(_ run: RunSummary, title: String) {
        let e = Edit.deleted(run: run.id, true)
        kept = runs.filter { $0.run != run.id } + [DeletedRun(
            run: run.id, start: run.start, title: title, distanceKm: run.distanceKm, durationSec: run.durationSec,
            at: Date().timeIntervalSince1970, edit: e.id)]
        save()
        EditQueue.shared.add([e])
        RiderRuns.shared.hide(run.id)
    }

    func restore(_ run: DeletedRun) {
        kept = runs.filter { $0.run != run.run }
        save()
        EditQueue.shared.add([Edit.deleted(run: run.run, false)])
    }

    private func save() {
        if let data = try? JSONEncoder().encode(kept) { Walk.defaults.set(data, forKey: key) }
    }
}

/// The You page's Recently deleted: each run this phone deleted in the last
/// 30 days, with Restore.
struct RecentlyDeletedSection: View {
    @ObservedObject private var deleted = RecentlyDeleted.shared
    @ObservedObject private var editQueue = EditQueue.shared
    @State private var restored: [String] = []

    var body: some View {
        let runs = deleted.runs
        if !runs.isEmpty || !restored.isEmpty {
            Section {
                ForEach(runs) { r in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(r.title)
                            Text("\(RunText.day(r.start)) \(RunText.clock(r.start)) · \(Units.current.distanceKm(r.distanceKm, 1)) · \(RunText.duration(r.durationSec))")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Restore") {
                            restored.append(r.title)
                            deleted.restore(r)
                        }
                        .buttonStyle(.borderless)
                    }
                }
                ForEach(restored, id: \.self) { t in
                    Text("\(t): coming back once it's imported again").font(.caption).foregroundStyle(.secondary)
                }
            } header: {
                Text("Recently deleted")
            } footer: {
                Text("Kept 30 days. Restore imports the run again from its file: its equipment and recorded pins come back; trims, top speed fixes, activity and pin changes don't.")
            }
        }
    }
}

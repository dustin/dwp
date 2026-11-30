import DwpFeed
import SwiftUI

// The iPhone companion: mainly here to carry the watch app, so it can be
// installed from the phone. It shows each spot's current reading too, and
// never a number without its age: it refreshes whenever it comes to the
// screen and every 30 s while there, says when it's updating or can't, and
// flags readings over 15 minutes old.
@main
struct DwpPhoneApp: App {
    var body: some Scene {
        WindowGroup { PhoneView() }
    }
}

struct PhoneView: View {
    @Environment(\.scenePhase) private var phase
    @State private var summary: Summary?
    @State private var loading = false
    @State private var fetchedAt: Date?
    @State private var failedAt: Date?

    var body: some View {
        NavigationStack {
            TimelineView(.periodic(from: .now, by: 10)) { tl in
                List {
                    Section { status(now: tl.date) }
                    ForEach(Spot.allCases) { spot in
                        row(spot, now: tl.date)
                    }
                    Section {
                        Text("The watch app and its complications install from the iPhone's Watch app, under Available Apps.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("downwind")
            .refreshable { await load() }
        }
        // Refresh on every return to the screen, then every 30 s while there.
        .task(id: phase) {
            guard phase == .active else { return }
            while !Task.isCancelled {
                await load()
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }

    /// Off screen for over a minute: what's shown may be behind.
    func behind(now: Date) -> Bool {
        guard let f = fetchedAt else { return true }
        return now.timeIntervalSince(f) > 60
    }

    @ViewBuilder
    func status(now: Date) -> some View {
        if loading {
            Label("Updating…", systemImage: "arrow.triangle.2.circlepath").foregroundStyle(.secondary)
        } else if let failedAt {
            Label("Can't update (tried \(FeedTime.clock(stampString(failedAt))))", systemImage: "exclamationmark.triangle")
                .foregroundStyle(.orange)
        } else if let fetchedAt {
            Text("Checked \(Int(now.timeIntervalSince(fetchedAt))) s ago").foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    func row(_ spot: Spot, now: Date) -> some View {
        let s = summary?.spots[spot.rawValue]
        VStack(alignment: .leading, spacing: 4) {
            Text(spot.label).font(.headline)
            if let reading = s?.now {
                let fresh = Freshness(stamp: reading.stamp, now: now)
                if fresh == .gone {
                    Text("No reading in the last hour (last \(Freshness.agoAndClock(reading.stamp, now: now)))")
                        .foregroundStyle(.secondary)
                } else {
                    Text("\(Int(reading.avg.rounded())) kn\(reading.dir.map { " · \($0)° \(Compass.name($0))" } ?? "")\(reading.windClass.map { " · \($0.label)" } ?? "")")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(fresh == .live ? .primary : .secondary)
                    Text(fresh == .live ? Freshness.agoAndClock(reading.stamp, now: now)
                                        : "Old reading: \(Freshness.agoAndClock(reading.stamp, now: now))")
                        .font(.subheadline.weight(fresh == .live ? .regular : .semibold))
                        .foregroundStyle(fresh == .live ? Color.secondary : Color.orange)
                }
            } else {
                Text(loading ? "Updating…" : "No reading").foregroundStyle(.secondary)
            }
            if let r = s?.rating, !r.dark, Freshness(stamp: r.stamp, now: now) != .gone {
                Text("Run \(r.score)/10\(r.best ? " · best bet" : "") · \(Freshness.ago(r.stamp, now: now))")
                    .font(.subheadline)
            }
        }
        .opacity(behind(now: now) && loading ? 0.4 : 1)
    }

    func load() async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        do {
            summary = try await FeedClient().summary()
            fetchedAt = Date()
            failedAt = nil
        } catch {
            failedAt = Date()
        }
    }

    func stampString(_ d: Date) -> String {
        let f = ISO8601DateFormatter()
        f.timeZone = FeedTime.hawaii
        return f.string(from: d)
    }
}

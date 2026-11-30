import DwpFeed
import SwiftUI

// The iPhone companion: mainly here to carry the watch app, so it can be
// installed from the phone (Xcode → iPhone, then the Watch app). It shows
// each spot's current reading too.
@main
struct DwpPhoneApp: App {
    var body: some Scene {
        WindowGroup { PhoneView() }
    }
}

struct PhoneView: View {
    @State private var summary: Summary?
    @State private var failed = false

    var body: some View {
        NavigationStack {
            List {
                ForEach(Spot.allCases) { spot in
                    let s = summary?.spots[spot.rawValue]
                    VStack(alignment: .leading, spacing: 4) {
                        Text(spot.label).font(.headline)
                        if let now = s?.now {
                            Text("\(Int(now.avg.rounded())) kn\(now.dir.map { " · \($0)° \(Compass.name($0))" } ?? "")\(now.windClass.map { " · \($0.label)" } ?? "")")
                            Text("at \(FeedTime.clock(now.stamp))").font(.caption).foregroundStyle(.secondary)
                        } else {
                            Text(failed ? "Couldn't load" : "Loading…").foregroundStyle(.secondary)
                        }
                        if let r = s?.rating, !r.dark {
                            Text("Run \(r.score)/10\(r.best ? " · best bet" : "")").font(.subheadline)
                        }
                    }
                }
                Section {
                    Text("The watch app and its complications install from the iPhone's Watch app, under Available Apps.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("downwind")
            .refreshable { await load() }
            .task { await load() }
        }
    }

    func load() async {
        do {
            summary = try await FeedClient().summary()
            failed = false
        } catch {
            failed = true
        }
    }
}

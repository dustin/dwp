import Combine
import DwpFeed
import Foundation

/// The phone's own runs with their stats before the server has them (dwp
/// #176): each upload's GPX through LocalRun, with runs/run-rules.json
/// (cached; until it has ever arrived, without beaches or land, and again
/// once it does). Worked out off the main thread; the Runs tab lists them
/// (LocalRun.merged) and an upload's page shows them. Mirrors LocalRuns.kt.
@MainActor
final class LocalRuns: ObservableObject {
    static let shared = LocalRuns()
    /// How long after import a run may still be missing from runs.csv (publish lag).
    static let recent: TimeInterval = 3 * 86_400

    /// By upload id.
    @Published private(set) var runs: [String: RunSummary] = [:]
    private var rules = RunRules.empty
    private var versions: [String: Int] = [:]
    private var working: Set<String> = []
    private var started = false
    private var watch: AnyCancellable?

    /// Once: the cached rules, then the CDN's, and every upload as the log changes.
    func start() {
        guard !started else { return }
        started = true
        let files = RiderRuns.shared.files
        Task {
            if let r = await Task.detached(priority: .utility, operation: {
                files.cached(SiteFiles.Path.runRules).flatMap { try? RunRules(json: $0.data) }
            }).value { rules = r }
            compute()
            let fresh = await files.refresh(SiteFiles.Path.runRules)
            if let fresh, let r = await Task.detached(priority: .utility, operation: { try? RunRules(json: fresh.data) }).value,
               r.version >= rules.version {
                rules = r
                compute()
            }
        }
        watch = Uploads.shared.$log.dropFirst().sink { [weak self] _ in
            Task { @MainActor in self?.compute() }
        }
    }

    private func compute() {
        let r = rules
        let log = Uploads.shared.log
        let now = Date()
        for u in log.uploads {
            let recent = u.state != .done || now.timeIntervalSince(u.created) < Self.recent
            if !LocalRun.listed(u) || !recent || working.contains(u.id)
                || (versions[u.id] ?? -1) >= r.version && runs[u.id] != nil {
                // a gear change shows at once, without computing again
                if let old = runs[u.id] {
                    let fresh = LocalRun.withGear(old, u)
                    if fresh != old { runs[u.id] = fresh }
                }
                continue
            }
            guard let gpx = Uploads.shared.gpx(u.id) else { continue }
            working.insert(u.id)
            Task {
                let (s, stats) = await Task.detached(priority: .utility) {
                    let p = LocalRun.process(gpx, rules: r)
                    return (LocalRun.summary(u, p, rules: r), p.stats)
                }.value
                working.remove(u.id)
                versions[u.id] = r.version
                if Uploads.shared.log[u.id] != nil { runs[u.id] = s }
                // set beside the server's once it's imported (dwp #195); not without the rules
                RunChecks.shared.add(upload: u.id, rules: r.version, stats: stats)
                // the rules (or the upload) may have changed meanwhile
                if r.version != rules.version { compute() }
            }
        }
        let ids = Set(log.uploads.map(\.id))
        if runs.keys.contains(where: { !ids.contains($0) }) { runs = runs.filter { ids.contains($0.key) } }
    }
}

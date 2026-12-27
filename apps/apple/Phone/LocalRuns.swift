import Combine
import DwpFeed
import Foundation

/// The phone's own runs with their stats before the server has them (dwp
/// #176): each upload's GPX through LocalRun, with runs/run-rules.json.
/// Worked out off the main thread; the Runs tab lists them
/// (LocalRun.merged) and an upload's page shows them. Mirrors LocalRuns.kt.
///
/// The least it can do (Dustin, 2026-12-27): each summary is kept on disk
/// with the rules version it was computed with, so a launch with nothing
/// new reads no rules and asks the network for nothing. The rules (2.6 MB,
/// mostly coastline) are read only when an upload needs computing, and
/// asked of the CDN then only if the cached copy is missing, older than a
/// day, or older than these ports. A summary computed without rules
/// (version 0: no beaches, no land) is computed again once they're here.
@MainActor
final class LocalRuns: ObservableObject {
    static let shared = LocalRuns()
    /// How long after import a run may still be missing from runs.csv (publish lag).
    static let recent: TimeInterval = 3 * 86_400
    /// A cached copy of the rules younger than this is used without asking.
    static let rulesAge: TimeInterval = 86_400

    /// By upload id.
    @Published private(set) var runs: [String: RunSummary] = [:]
    /// What's on disk: each summary and the rules version it was computed with.
    private var kept: [String: Kept] = [:]
    /// Read when first needed; nil until then.
    private var rules: RunRules?
    private var loadingRules = false
    private var working: Set<String> = []
    private var started = false
    private var watch: AnyCancellable?

    private struct Kept: Codable {
        var summary: RunSummary
        var version: Int
    }

    private var file: URL {
        let base = Walk.on ? Walk.storage : FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("local-runs.json")
    }

    /// Once: the kept summaries, then every upload as the log changes.
    func start() {
        guard !started else { return }
        started = true
        let file = file
        Task {
            if let k = await Task.detached(priority: .utility, operation: {
                (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([String: Kept].self, from: $0) }
            }).value {
                kept = k
            }
            compute()
        }
        watch = Uploads.shared.$log.dropFirst().sink { [weak self] _ in
            Task { @MainActor in self?.compute() }
        }
    }

    /// A kept summary that needs no rules: computed with these ports' rules.
    private func done(_ id: String) -> Kept? {
        guard let k = kept[id], k.version >= RunRules.version else { return nil }
        return k
    }

    private func compute() {
        let log = Uploads.shared.log
        let now = Date()
        var shown: [String: RunSummary] = [:]
        var todo: [Upload] = []
        for u in log.uploads where LocalRun.listed(u) {
            let recent = u.state != .done || now.timeIntervalSince(u.created) < Self.recent
            guard recent else { continue }
            if let k = done(u.id) ?? (working.contains(u.id) ? kept[u.id] : nil) {
                // a gear change shows at once, without computing again
                shown[u.id] = LocalRun.withGear(k.summary, u)
            } else {
                if let k = kept[u.id] { shown[u.id] = LocalRun.withGear(k.summary, u) }
                if !working.contains(u.id) { todo.append(u) }
            }
        }
        if shown != runs { runs = shown }
        // Forget what's no longer listed or recent.
        if kept.keys.contains(where: { shown[$0] == nil }) {
            kept = kept.filter { shown[$0.key] != nil }
            save()
        }
        guard !todo.isEmpty else { return }
        guard let r = rules else {
            loadRules()
            return
        }
        // Nothing better to compute with than what's kept.
        let todoNow = todo.filter { (kept[$0.id]?.version ?? -1) < r.version }
        for u in todoNow {
            guard let gpx = Uploads.shared.gpx(u.id) else { continue }
            working.insert(u.id)
            Task {
                let (s, stats) = await Task.detached(priority: .utility) {
                    let p = LocalRun.process(gpx, rules: r)
                    return (LocalRun.summary(u, p, rules: r), p.stats)
                }.value
                working.remove(u.id)
                if Uploads.shared.log[u.id] != nil {
                    kept[u.id] = Kept(summary: s, version: r.version)
                    save()
                }
                // set beside the server's once it's imported (dwp #195); not without the rules
                RunChecks.shared.add(upload: u.id, rules: r.version, stats: stats)
                compute()
            }
        }
    }

    /// The cached rules, and the CDN's when that copy is missing, a day
    /// old, or older than these ports; then compute again.
    private func loadRules() {
        guard !loadingRules else { return }
        loadingRules = true
        let files = RiderRuns.shared.files
        Task {
            let cached = await Task.detached(priority: .utility, operation: { () -> (RunRules, Date)? in
                guard let c = files.cached(SiteFiles.Path.runRules), let r = try? RunRules(json: c.data) else { return nil }
                return (r, c.fetched)
            }).value
            var best = cached?.0
            let stale = cached.map { $0.0.version < RunRules.version || Date().timeIntervalSince($0.1) > Self.rulesAge } ?? true
            if stale, let fresh = await files.refresh(SiteFiles.Path.runRules),
               let r = await Task.detached(priority: .utility, operation: { try? RunRules(json: fresh.data) }).value,
               r.version >= (best?.version ?? 0) {
                best = r
            }
            rules = best ?? RunRules.empty
            loadingRules = false
            compute()
        }
    }

    private func save() {
        let file = file
        guard let data = try? JSONEncoder().encode(kept) else { return }
        Task.detached(priority: .utility) { try? data.write(to: file, options: .atomic) }
    }
}

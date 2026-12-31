import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The site's published files (dwp #103): runs/riders.csv, a rider's
/// runs.csv, together.csv, run_buoy.csv, crashes.csv, summary.json, and
/// each run's data.csv and run.json, read from the CDN the site reads.
///
/// Cache first, always: `cached` is the last good copy on disk (however old,
/// with when it was fetched), so a screen draws at once, and `refresh` asks
/// the CDN in the background with a short timeout, conditionally (ETag), so
/// an unchanged file costs a 304. A failed refresh keeps the old copy and
/// returns nil; nothing here throws at a screen.
public struct SiteFiles: Sendable {
    public static let defaultBase = URL(string: "https://d2qwe1xndvncw9.cloudfront.net/runs/")!
    /// The wind stations' readings (StationWind), cached apart from runs/.
    public static let windBase = URL(string: "https://d2qwe1xndvncw9.cloudfront.net/wind/")!
    public static var windCacheDir: URL? { defaultCacheDir?.appendingPathComponent("wind", isDirectory: true) }
    /// Lists are small; a track is a few hundred kB on a slow beach
    /// connection, and the screen has the cached copy (or a spinner) meanwhile.
    public static let timeout: TimeInterval = 8

    public var base: URL
    public var session: URLSession
    public var cacheDir: URL?

    public static var defaultCacheDir: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("site", isDirectory: true)
    }

    public init(base: URL = SiteFiles.defaultBase, session: URLSession = .shared,
                cacheDir: URL? = SiteFiles.defaultCacheDir) {
        self.base = base
        self.session = session
        self.cacheDir = cacheDir
    }

    /// A file's path under runs/, as publish names it.
    public enum Path {
        public static let riders = "riders.csv"
        public static let activities = "activities.csv"
        /// Every beach's start and finish lines (dwp #138).
        public static let beachLines = "beach-lines.json"
        /// What the apps compute a run's stats with (dwp #176): beaches, timing lines, coastline.
        public static let runRules = "run-rules.json"
        public static func list(_ rider: String, _ name: String) -> String { "rider=\(rider)/\(name)" }
        public static func runs(_ rider: String) -> String { list(rider, "runs.csv") }
        public static func together(_ rider: String) -> String { list(rider, "together.csv") }
        public static func runBuoy(_ rider: String) -> String { list(rider, "run_buoy.csv") }
        public static func crashes(_ rider: String) -> String { list(rider, "crashes.csv") }
        public static func summary(_ rider: String) -> String { list(rider, "summary.json") }
        public static func track(_ rider: String, _ id: String) -> String { "rider=\(rider)/dwid=\(id)/data.csv" }
        public static func runJSON(_ rider: String, _ id: String) -> String { "rider=\(rider)/dwid=\(id)/run.json" }
        /// A run's ocean current minutes (dwp #241); only runs off Kīhei and the north shore have one.
        public static func current(_ rider: String, _ id: String) -> String { "rider=\(rider)/dwid=\(id)/current.csv" }
    }

    public struct Copy: Sendable {
        public var data: Data
        /// When it was last fetched (or confirmed unchanged).
        public var fetched: Date
    }

    /// The last good copy on disk, however old.
    public func cached(_ path: String) -> Copy? {
        let t0 = Timing.now()
        guard let file = file(path), let data = try? Data(contentsOf: file) else { return nil }
        Timing.disk(url(path).absoluteString, bytes: data.count, since: t0)
        let at = (try? FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate]) as? Date
        return Copy(data: data, fetched: at ?? .distantPast)
    }

    /// Fetches the file if it changed: the new copy, the cached one when the
    /// CDN says it's unchanged, or nil when the fetch failed (no network, a
    /// timeout, not published yet).
    @discardableResult
    public func refresh(_ path: String) async -> Copy? {
        var req = URLRequest(url: url(path))
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.timeoutInterval = Self.timeout
        let old = cached(path)
        if old != nil, let tag = etag(path) { req.setValue(tag, forHTTPHeaderField: "If-None-Match") }
        guard let (data, resp) = try? await session.data(for: req), let http = resp as? HTTPURLResponse else {
            return nil
        }
        let now = Date()
        if http.statusCode == 304, let old, let file = file(path) {
            try? FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: file.path)
            return Copy(data: old.data, fetched: now)
        }
        guard http.statusCode == 200 else { return nil }
        if let file = file(path) {
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: file, options: .atomic)
            if let tag = http.value(forHTTPHeaderField: "ETag") {
                try? Data(tag.utf8).write(to: file.appendingPathExtension("etag"), options: .atomic)
            }
        }
        return Copy(data: data, fetched: now)
    }

    /// The cached copy at once if there is one, else a fetch: for a screen
    /// that can't draw without the file (a run's track).
    public func load(_ path: String) async -> Copy? {
        if let c = cached(path) { return c }
        return await refresh(path)
    }

    public func url(_ path: String) -> URL {
        // A path's "=" stays as it is: the CDN serves rider=dustin/... as written.
        URL(string: path, relativeTo: base)!.absoluteURL
    }

    func file(_ path: String) -> URL? {
        cacheDir?.appendingPathComponent(path)
    }

    func etag(_ path: String) -> String? {
        file(path).flatMap { try? String(contentsOf: $0.appendingPathExtension("etag"), encoding: .utf8) }
    }
}

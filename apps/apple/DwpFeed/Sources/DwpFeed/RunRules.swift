import Foundation

/// runs/run-rules.json (dwp #176, dwp_publish.run_rules): what a run's
/// stats are computed with besides its own points. The beaches, their edges
/// and timing lines as run-stats.sql reads them (for ImportStats), and the
/// coastline nearest land is found on (for NearestLand). version says which
/// rules: the apps' ports follow the server's, and a run computed with an
/// older version is computed again. Mirrors RunRules.kt.
public struct RunRules: Sendable {
    /// The version these ports compute: dwp_publish.RUN_RULES_VERSION.
    public static let version = 1

    public var version: Int
    /// id to (name, region).
    public var beaches: [String: (name: String, region: String?)]
    public var edges: ImportStats.Beaches
    /// Per island, its rings as flat [lat, lon, lat, lon, ...].
    public var coast: [[[Double]]]
    public let land: NearestLand

    public init(version: Int, beaches: [String: (name: String, region: String?)], edges: ImportStats.Beaches, coast: [[[Double]]]) {
        self.version = version; self.beaches = beaches; self.edges = edges; self.coast = coast
        land = NearestLand(coast)
    }

    /// Before the file has ever arrived: no beaches, no coastline. A run
    /// computed with it is computed again once the file is here.
    public static let empty = RunRules(version: 0, beaches: [:], edges: ImportStats.Beaches(edges: [], lines: []), coast: [])

    public init(json data: Data) throws {
        guard let o = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CocoaError(.coderReadCorrupt)
        }
        func d(_ v: Any) -> Double { (v as! NSNumber).doubleValue }
        version = (o["version"] as? NSNumber)?.intValue ?? 0
        var bs: [String: (name: String, region: String?)] = [:]
        for b in o["beaches"] as? [[String: Any]] ?? [] {
            if let id = b["id"] as? String, let name = b["name"] as? String { bs[id] = (name, b["region"] as? String) }
        }
        beaches = bs
        let e = (o["edges"] as? [[Any]] ?? []).map {
            ImportStats.BeachEdge(beach: $0[0] as! String, part: ($0[1] as! NSNumber).intValue,
                                  poly: ($0[2] as! NSNumber).boolValue, ax: d($0[3]), ay: d($0[4]), bx: d($0[5]), by: d($0[6]))
        }
        let l = (o["lines"] as? [[Any]] ?? []).map {
            ImportStats.CourseEdge(beach: $0[0] as! String, kind: $0[1] as! String,
                                   ax: d($0[2]), ay: d($0[3]), bx: d($0[4]), by: d($0[5]))
        }
        edges = ImportStats.Beaches(edges: e, lines: l)
        coast = (o["coast"] as? [[[Any]]] ?? []).map { $0.map { $0.map(d) } }
        land = NearestLand(coast)
    }
}

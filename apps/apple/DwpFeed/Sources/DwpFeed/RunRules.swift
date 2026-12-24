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
        // JSONDecoder, not JSONSerialization: on Linux the latter read some
        // coastline numbers an ulp off, and nearest land has to be exact.
        let f = try JSONDecoder().decode(File.self, from: data)
        var bs: [String: (name: String, region: String?)] = [:]
        for b in f.beaches ?? [] { bs[b.id] = (b.name, b.region) }
        self.init(version: f.version ?? 0, beaches: bs,
                  edges: ImportStats.Beaches(edges: (f.edges ?? []).map(\.edge), lines: (f.lines ?? []).map(\.line)),
                  coast: f.coast ?? [])
    }

    private struct File: Decodable {
        var version: Int?
        var beaches: [Beach]?
        var edges: [EdgeRow]?
        var lines: [LineRow]?
        var coast: [[[Double]]]?
    }

    private struct Beach: Decodable {
        var id: String
        var name: String
        var region: String?
    }

    /// [beach, part, poly, ax, ay, bx, by]
    private struct EdgeRow: Decodable {
        var edge: ImportStats.BeachEdge
        init(from decoder: Decoder) throws {
            var c = try decoder.unkeyedContainer()
            edge = ImportStats.BeachEdge(beach: try c.decode(String.self), part: try c.decode(Int.self),
                                         poly: try c.decode(Bool.self), ax: try c.decode(Double.self),
                                         ay: try c.decode(Double.self), bx: try c.decode(Double.self), by: try c.decode(Double.self))
        }
    }

    /// [beach, kind, ax, ay, bx, by]
    private struct LineRow: Decodable {
        var line: ImportStats.CourseEdge
        init(from decoder: Decoder) throws {
            var c = try decoder.unkeyedContainer()
            line = ImportStats.CourseEdge(beach: try c.decode(String.self), kind: try c.decode(String.self),
                                          ax: try c.decode(Double.self), ay: try c.decode(Double.self),
                                          bx: try c.decode(Double.self), by: try c.decode(Double.self))
        }
    }
}

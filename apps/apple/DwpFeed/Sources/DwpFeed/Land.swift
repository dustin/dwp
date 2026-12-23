import Foundation

/// The island outlines, for the run screen's Land field (#119): how far to
/// the nearest coast and which way. Resources/islands.json is the site's
/// web/lib/data/islands.json (db/islands/islands-geojson.py writes both),
/// bundled so it works offshore with no phone or network. The math is the
/// live map's landDistance (live-map.js), planar around the point; the
/// cases in testcases/land-distance.json hold all the copies to it. Keep in
/// step with the Android Land.kt.
public struct Land: Sendable {
    /// Each ring as flat lon, lat pairs, closed, and its box (south, west,
    /// north, east) to skip rings that can't be nearer.
    public let rings: [[Double]]
    let boxes: [[Double]]

    static let kx = 111320.0
    static let ky = 110540.0

    public struct Nearest: Sendable, Equatable {
        /// Meters to the coast, 0 on land.
        public var meters: Double
        /// Degrees from north to the nearest coast point; nil on land.
        public var bearing: Double?
    }

    /// Rings as [[lon, lat]] (GeoJSON order).
    public init(rings: [[[Double]]]) {
        var rs: [[Double]] = []
        var bs: [[Double]] = []
        for ring in rings where ring.count >= 2 {
            rs.append(ring.flatMap { [$0[0], $0[1]] })
            let lons = ring.map { $0[0] }, lats = ring.map { $0[1] }
            bs.append([lats.min()!, lons.min()!, lats.max()!, lons.max()!])
        }
        self.rings = rs
        self.boxes = bs
    }

    public func nearest(lat: Double, lon: Double) -> Nearest? {
        guard !rings.isEmpty else { return nil }
        let kx = Self.kx * cos(lat * .pi / 180), ky = Self.ky
        var best = Double.infinity
        var bx0 = 0.0, by0 = 0.0
        for (ring, box) in zip(rings, boxes) {
            // Farther than the best so far even at the box's nearest edge:
            // nothing in it is nearer, and the point isn't in it.
            let ex = max(0, box[1] - lon, lon - box[3]) * kx
            let ey = max(0, box[0] - lat, lat - box[2]) * ky
            if (ex * ex + ey * ey).squareRoot() > best { continue }
            var inside = false
            let n = ring.count / 2
            var j = n - 1
            for i in 0..<n {
                let ax = (ring[2 * j] - lon) * kx, ay = (ring[2 * j + 1] - lat) * ky
                let bx = (ring[2 * i] - lon) * kx, by = (ring[2 * i + 1] - lat) * ky
                if (ay > 0) != (by > 0), 0 < ((ax - bx) * (0 - by)) / (ay - by) + bx { inside.toggle() }
                let dx = bx - ax, dy = by - ay, l2 = dx * dx + dy * dy
                let t = l2 > 0 ? max(0, min(1, -(ax * dx + ay * dy) / l2)) : 0
                let px = ax + t * dx, py = ay + t * dy
                let d = (px * px + py * py).squareRoot()
                if d < best { best = d; bx0 = px; by0 = py }
                j = i
            }
            if inside { return Nearest(meters: 0, bearing: nil) }
        }
        let b = atan2(bx0, by0) * 180 / .pi
        return Nearest(meters: best, bearing: b < 0 ? b + 360 : b)
    }

    /// From islands.json (a GeoJSON FeatureCollection of Polygons; the
    /// outer ring of each).
    public static func decode(_ data: Data) -> Land? {
        struct FC: Decodable {
            struct F: Decodable {
                struct G: Decodable { var coordinates: [[[Double]]] }
                var geometry: G
            }
            var features: [F]
        }
        guard let fc = try? JSONDecoder().decode(FC.self, from: data) else { return nil }
        return Land(rings: fc.features.compactMap { $0.geometry.coordinates.first })
    }

    private final class Once: @unchecked Sendable {
        let lock = NSLock()
        var land: Land?
        var started = false
    }
    private static let once = Once()

    /// The bundled outlines once they're read; nil until then. The first
    /// call starts reading them off the main thread, so a run page never
    /// waits on it (the apps open instantly).
    public static func bundled() -> Land? {
        once.lock.lock()
        defer { once.lock.unlock() }
        if !once.started {
            once.started = true
            DispatchQueue.global(qos: .utility).async {
                let l = Bundle.module.url(forResource: "islands", withExtension: "json")
                    .flatMap { try? Data(contentsOf: $0) }.flatMap(Land.decode)
                Land.once.lock.lock()
                Land.once.land = l
                Land.once.lock.unlock()
            }
        }
        return once.land
    }
}

/// Where the rider is, for the Land and Beach fields: the nearest coast
/// and the nearest beach in the beaches list, from the last fix.
public struct Whereabouts: Sendable, Equatable {
    public var land: Land.Nearest?
    public var beach: String?
    public var beachMeters: Double?
    public var beachBearing: Double?

    public init(lat: Double, lon: Double, land: Land?, beaches: [Beach]) {
        self.land = land?.nearest(lat: lat, lon: lon)
        if let b = beaches.min(by: { Geo.meters(lat, lon, $0.lat, $0.lon) < Geo.meters(lat, lon, $1.lat, $1.lon) }) {
            beach = b.name
            beachMeters = Geo.meters(lat, lon, b.lat, b.lon)
            beachBearing = Geo.bearing(lat, lon, b.lat, b.lon)
        }
    }
}

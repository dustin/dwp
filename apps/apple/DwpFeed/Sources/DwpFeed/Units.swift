import Foundation

/// How numbers read for the person (dwp #255): their own choice of wind,
/// speed, distance, temperature, height, clock and date, the same for all
/// their devices (dwp-api keeps it; every /app reply's state.units).
/// testcases/units.json holds these rules and the cases web/lib/components/
/// units.js and the Android feed's Units.kt run too. Stored data doesn't
/// change: wind stays knots, speeds km/h, distances meters, heights feet,
/// Hawaii time. Best km stays a kilometer whatever the choice.
public struct Units: Equatable, Codable {
    public var wind = "kn"
    public var speed = "kmh"
    public var distance = "km"
    public var temperature = "c"
    public var height = "ft"
    public var clock = "24"
    public var date = "iso"

    public init() {}

    public static let kinds = ["wind", "speed", "distance", "temperature", "height", "clock", "date"]
    public static let choices: [String: [String]] = [
        "wind": ["kn", "mph", "kmh", "ms"],
        "speed": ["kmh", "mph", "kn"],
        "distance": ["km", "mi", "nm"],
        "temperature": ["c", "f"],
        "height": ["ft", "m"],
        "clock": ["24", "12"],
        "date": ["iso", "mdy", "dmy"],
    ]
    public static let defaults: [String: String] = choices.mapValues { $0[0] }
    public static let windPerKn: [String: Double] = ["kn": 1, "mph": 1.150779, "kmh": 1.852, "ms": 0.514444]
    public static let speedPerKmh: [String: Double] = ["kmh": 1, "mph": 0.621371, "kn": 0.539957]
    public static let distanceUnitM: [String: Double] = ["km": 1000, "mi": 1609.344, "nm": 1852]
    public static let heightPerFt: [String: Double] = ["ft": 1, "m": 0.3048]
    public static let labels: [String: [String: String]] = [
        "wind": ["kn": "kn", "mph": "mph", "kmh": "km/h", "ms": "m/s"],
        "speed": ["kmh": "km/h", "mph": "mph", "kn": "kn"],
        "distance": ["km": "km", "mi": "mi", "nm": "nm"],
        "temperature": ["c": "°C", "f": "°F"],
        "height": ["ft": "ft", "m": "m"],
    ]
    /// What the You → Units screen calls each choice.
    public static let names: [String: [String: String]] = [
        "wind": ["kn": "Knots", "mph": "mph", "kmh": "km/h", "ms": "m/s"],
        "speed": ["kmh": "km/h", "mph": "mph", "kn": "Knots"],
        "distance": ["km": "Kilometers", "mi": "Miles", "nm": "Nautical miles"],
        "temperature": ["c": "°C", "f": "°F"],
        "height": ["ft": "Feet", "m": "Meters"],
        "clock": ["24": "24-hour", "12": "12-hour"],
        "date": ["iso": "2026-12-31", "mdy": "12/31/2026", "dmy": "31/12/2026"],
    ]

    /// The person's units, for code that formats without one at hand. The
    /// app sets it from its cache at start and from each reply's state.units.
    public static var current = Units()

    /// Each kind's value if it's one of its choices, else the fallback's.
    public static func from(_ m: [String: String], fallback: Units = Units()) -> Units {
        var u = fallback
        for k in kinds {
            if let v = m[k], choices[k]!.contains(v) { u[k] = v }
        }
        return u
    }

    public subscript(kind: String) -> String? {
        get {
            switch kind {
            case "wind": wind
            case "speed": speed
            case "distance": distance
            case "temperature": temperature
            case "height": height
            case "clock": clock
            case "date": date
            default: nil
            }
        }
        set {
            guard let v = newValue else { return }
            switch kind {
            case "wind": wind = v
            case "speed": speed = v
            case "distance": distance = v
            case "temperature": temperature = v
            case "height": height = v
            case "clock": clock = v
            case "date": date = v
            default: break
            }
        }
    }

    /// This choice with one kind changed; a value that isn't a choice changes nothing.
    public func with(_ kind: String, _ value: String) -> Units {
        var m = asMap
        m[kind] = value
        return Units.from(m, fallback: self)
    }

    public var asMap: [String: String] {
        Dictionary(uniqueKeysWithValues: Units.kinds.map { ($0, self[$0]!) })
    }

    public var isDefault: Bool { self == Units() }

    public var windLabel: String { Units.labels["wind"]![wind]! }
    public var speedLabel: String { Units.labels["speed"]![speed]! }
    public var distanceLabel: String { Units.labels["distance"]![distance]! }
    public var temperatureLabel: String { Units.labels["temperature"]![temperature]! }
    public var heightLabel: String { Units.labels["height"]![height]! }
    public var distanceUnitM: Double { Units.distanceUnitM[distance]! }

    public func windOf(_ kn: Double) -> Double { kn * Units.windPerKn[wind]! }
    public func speedOf(_ kmh: Double) -> Double { kmh * Units.speedPerKmh[speed]! }
    public func distanceOf(_ m: Double) -> Double { m / distanceUnitM }
    public func heightOf(_ ft: Double) -> Double { ft * Units.heightPerFt[height]! }
    public func tempOf(_ c: Double) -> Double { temperature == "f" ? c * 9 / 5 + 32 : c }

    /// Wind as a bare number: whole, or one place in m/s.
    public func windNum(_ kn: Double) -> String { Units.fixed(windOf(kn), wind == "ms" ? 1 : 0) }

    /// "18g24 kn 345°".
    public func wind(_ avg: Double, _ gust: Double, _ dir: Double?) -> String {
        "\(windNum(avg))g\(windNum(gust)) \(windLabel)" + (dir.map { " \(Int($0.rounded()) % 360)°" } ?? "")
    }

    public func windValue(_ kn: Double) -> String { "\(windNum(kn)) \(windLabel)" }

    public func speedNum(_ kmh: Double) -> String { Units.fixed(speedOf(kmh), 1) }
    public func speed(_ kmh: Double) -> String { "\(speedNum(kmh)) \(speedLabel)" }
    /// A speed to the whole unit: "24 km/h", for a glance.
    public func speedWhole(_ kmh: Double) -> String { "\(Units.fixed(speedOf(kmh), 0)) \(speedLabel)" }

    /// A distance given in km, to `places` in the person's unit: "12.4 km", "7.7 mi".
    public func distanceKm(_ km: Double, _ places: Int) -> String {
        "\(Units.fixed(distanceOf(km * 1000), places)) \(distanceLabel)"
    }

    /// Two places in the unit; under 1 km whole meters, or under 1000 ft whole feet with miles.
    public func distance(_ m: Double) -> String {
        if distance == "mi" {
            let ft = m / 0.3048
            if ft < 999.5 { return "\(Units.fixed(ft, 0)) ft" }
        } else if m < 999.5 {
            return "\(Units.fixed(m, 0)) m"
        }
        return "\(Units.fixed(distanceOf(m), 2)) \(distanceLabel)"
    }

    /// For a glance (live views): "640 m", "1.2 km", "12 km"; feet with miles.
    public func distanceRough(_ m: Double) -> String {
        if distance == "mi" {
            let ft = m / 0.3048
            if ft < 995 { return "\(Int((ft / 10).rounded()) * 10) ft" }
        } else if m < 995 {
            return "\(Int((m / 10).rounded()) * 10) m"
        }
        let v = distanceOf(m)
        return "\(Units.fixed(v, v < 9.95 ? 1 : 0)) \(distanceLabel)"
    }

    /// Minutes per distance unit, for charts.
    public func paceMinutes(_ kmh: Double) -> Double { 60 * (distanceUnitM / 1000) / kmh }
    public func paceNoUnit(_ kmh: Double) -> String { Units.mss(3600 * (distanceUnitM / 1000) / kmh) }
    public func pace(_ kmh: Double) -> String { "\(paceNoUnit(kmh))/\(distanceLabel)" }

    public func temperature(_ c: Double) -> String { "\(Units.fixed(tempOf(c), 1)) \(temperatureLabel)" }
    public func height(_ ft: Double) -> String { "\(Units.fixed(heightOf(ft), 1)) \(heightLabel)" }
    /// A height to the whole unit: "9 ft", "3 m".
    public func heightWhole(_ ft: Double) -> String { "\(Units.fixed(heightOf(ft), 0)) \(heightLabel)" }

    /// DateFormatter patterns for the clock and date.
    public var clockPattern: String { clock == "12" ? "h:mm a" : "HH:mm" }
    public var clockSecondsPattern: String { clock == "12" ? "h:mm:ss a" : "HH:mm:ss" }
    public var datePattern: String {
        switch date {
        case "mdy": "MM/dd/yyyy"
        case "dmy": "dd/MM/yyyy"
        default: "yyyy-MM-dd"
        }
    }
    public var dateTimePattern: String { "\(datePattern) \(clockPattern)" }

    /// "14:30" or "2:30 PM", Hawaii time.
    public func clock(_ t: Double) -> String { Units.hawaii(clockPattern).string(from: Date(timeIntervalSince1970: t)) }
    public func clockSeconds(_ t: Double) -> String {
        Units.hawaii(clockSecondsPattern).string(from: Date(timeIntervalSince1970: t))
    }
    /// "2026-12-31", "12/31/2026" or "31/12/2026", Hawaii's day.
    public func date(_ t: Double) -> String { Units.hawaii(datePattern).string(from: Date(timeIntervalSince1970: t)) }

    private static var formatters: [String: DateFormatter] = [:]
    private static let formattersLock = NSLock()

    /// A Hawaii-time formatter for a pattern, made once.
    public static func hawaii(_ pattern: String) -> DateFormatter {
        formattersLock.lock()
        defer { formattersLock.unlock() }
        if let f = formatters[pattern] { return f }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "Pacific/Honolulu")
        f.dateFormat = pattern
        if pattern.contains("a") { f.amSymbol = "AM"; f.pmSymbol = "PM" }
        formatters[pattern] = f
        return f
    }

    /// As JavaScript's toFixed: the double's own value, a tie rounded up.
    public static func fixed(_ v: Double, _ places: Int) -> String {
        let scale = pow(10, Double(places))
        let s = v * scale
        if s - s.rounded(.down) == 0.5 {
            return String(format: "%.\(places)f", (s.rounded(.down) + 1) / scale)
        }
        return String(format: "%.\(places)f", v)
    }

    private static func mss(_ totalSeconds: Double) -> String {
        let t = Int(totalSeconds.rounded())
        return String(format: "%d:%02d", t / 60, t % 60)
    }
}

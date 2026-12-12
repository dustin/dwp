import Foundation

/// A color the rider picked for someone (Rider colors on the phone), used on
/// the radar, the Near field, Who's out and the live map. Riders with none
/// keep the color their name gives them. Kept on the phone and the watch
/// only, as rider name → hue raw value.
public enum RiderHue: String, CaseIterable, Codable, Sendable, Identifiable {
    case yellow, orange, red, pink, purple, blue, cyan, green, white

    public var id: String { rawValue }
    public var label: String { rawValue.capitalized }

    /// sRGB, 0...1.
    public var rgb: (red: Double, green: Double, blue: Double) {
        switch self {
        case .yellow: return Self.hex(0xFFD60A)
        case .orange: return Self.hex(0xFF9F0A)
        case .red: return Self.hex(0xFF453A)
        case .pink: return Self.hex(0xFF375F)
        case .purple: return Self.hex(0xBF5AF2)
        case .blue: return Self.hex(0x0A84FF)
        case .cyan: return Self.hex(0x64D2FF)
        case .green: return Self.hex(0x30D158)
        case .white: return Self.hex(0xFFFFFF)
        }
    }

    static func hex(_ v: Int) -> (red: Double, green: Double, blue: Double) {
        (Double((v >> 16) & 0xFF) / 255, Double((v >> 8) & 0xFF) / 255, Double(v & 0xFF) / 255)
    }

    /// Where they're kept (UserDefaults), on the phone and the watch.
    public static let key = "rider-colors"

    /// The picks, from what's kept: unknown hues are dropped, names lowercased.
    public static func picks(_ raw: [String: String]?) -> [String: RiderHue] {
        var out: [String: RiderHue] = [:]
        for (r, h) in raw ?? [:] { if let hue = RiderHue(rawValue: h) { out[r.lowercased()] = hue } }
        return out
    }

    /// This rider's pick, if any.
    public static func of(_ rider: String, in raw: [String: String]?) -> RiderHue? {
        guard let h = raw?[rider.lowercased()] ?? raw?[rider] else { return nil }
        return RiderHue(rawValue: h)
    }
}

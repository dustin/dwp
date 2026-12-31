import DwpFeed
import SwiftUI

// Small views the app and the complications share.

public extension WindClass {
    /// The colors in web/lib/data/wind-quality.json.
    var color: Color {
        switch self {
        case .magic: return Color(red: 0x14 / 255, green: 0xb8 / 255, blue: 0xa6 / 255)
        case .good: return Color(red: 0x3c / 255, green: 0xa9 / 255, blue: 0x51 / 255)
        case .hard: return Color(red: 0xef / 255, green: 0xb1 / 255, blue: 0x18 / 255)
        case .light: return Color(white: 0.6)
        case .nogo: return Color(red: 0xe8 / 255, green: 0x45 / 255, blue: 0x3c / 255)
        }
    }
}

public func classColor(_ c: WindClass?) -> Color { c?.color ?? .secondary }

/// An arrow pointing up; rotate it to the heading it should point to.
public struct ArrowShape: Shape {
    public init() {}

    public func path(in r: CGRect) -> Path {
        let w = r.width, h = r.height, x = r.minX, y = r.minY
        var p = Path()
        p.move(to: CGPoint(x: x + w / 2, y: y))
        p.addLine(to: CGPoint(x: x + w, y: y + h * 0.45))
        p.addLine(to: CGPoint(x: x + w * 0.62, y: y + h * 0.45))
        p.addLine(to: CGPoint(x: x + w * 0.62, y: y + h))
        p.addLine(to: CGPoint(x: x + w * 0.38, y: y + h))
        p.addLine(to: CGPoint(x: x + w * 0.38, y: y + h * 0.45))
        p.addLine(to: CGPoint(x: x, y: y + h * 0.45))
        p.closeSubpath()
        return p
    }
}

/// A ring with an arrow pointing downwind: wind from `from` degrees blows
/// toward from + 180. A tick marks north.
public struct WindDial: View {
    var from: Int?
    var color: Color

    public init(from: Int?, color: Color) {
        self.from = from
        self.color = color
    }

    public var body: some View {
        GeometryReader { g in
            let s = min(g.size.width, g.size.height)
            ZStack {
                Circle().stroke(.secondary.opacity(0.5), lineWidth: 1)
                Rectangle().fill(.secondary).frame(width: 1.5, height: s * 0.12)
                    .offset(y: -s * 0.44)
                if let from {
                    ArrowShape().fill(color)
                        .frame(width: s * 0.34, height: s * 0.62)
                        .rotationEffect(.degrees(Double(from + 180)))
                }
            }
            .frame(width: s, height: s)
            .position(x: g.size.width / 2, y: g.size.height / 2)
        }
    }
}

/// A line through the values (nil = gap), scaled to its own range.
public struct Sparkline: View {
    var values: [Double?]
    var color: Color

    public init(_ values: [Double?], color: Color) {
        self.values = values
        self.color = color
    }

    public var body: some View {
        GeometryReader { g in
            let vs = values.compactMap { $0 }
            let lo = (vs.min() ?? 0) - 1, hi = (vs.max() ?? 1) + 1
            let n = max(1, values.count - 1)
            Path { p in
                var pen = false
                for (i, v) in values.enumerated() {
                    guard let v else { pen = false; continue }
                    let pt = CGPoint(x: g.size.width * CGFloat(i) / CGFloat(n),
                                     y: g.size.height * (1 - CGFloat((v - lo) / (hi - lo))))
                    if pen { p.addLine(to: pt) } else { p.move(to: pt) }
                    pen = true
                }
            }
            .stroke(color, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
        }
    }
}

/// "good" in a tinted capsule.
public struct ClassBadge: View {
    var c: WindClass?

    public init(_ c: WindClass?) { self.c = c }

    public var body: some View {
        if let c {
            Text(c.label)
                .font(.caption2)
                .padding(.horizontal, 6)
                .padding(.vertical, 1)
                .background(Capsule().fill(c.color.opacity(0.25)))
                .overlay(Capsule().stroke(c.color, lineWidth: 1))
        }
    }
}

/// Wind in knots as the person reads it (dwp #255): "17" knots, "20" mph,
/// "8.7" m/s; or "–". `windUnit()` is its label.
public func kn(_ v: Double?) -> String { v.map { Units.current.windNum($0) } ?? "–" }

/// The person's wind unit: "kn", "mph", "km/h" or "m/s".
public func windUnit() -> String { Units.current.windLabel }

/// Average and gust as the site writes wind: "14g20", or "14" without a gust.
public func knGust(_ avg: Double?, _ gust: Double?) -> String { kn(avg) + (gust.map { "g\(kn($0))" } ?? "") }

import DwpFeed
import SwiftUI

// One run page as the watch draws it. Shared so the phone's screen editor
// can show the same thing with sample values (RunNow.sample).

/// One page: its layout's slots.
struct PageView: View {
    let page: RunPage
    let now: RunNow
    /// RunScreen.showUnits.
    var units = true

    /// Always as many slots as the layout draws, even mid-edit: a short
    /// page must never index past its end (it crashed the phone's editor).
    /// (Outside body: a mutating statement there is a ViewBuilder error.)
    private var slots: [Slot] {
        var fitted = page
        fitted.fit()
        return fitted.slots
    }

    var body: some View {
        let s = slots
        switch page.layout {
        case .one:
            Cell(slot: s[0], now: now, size: 110)
        case .two:
            VStack(spacing: 4) {
                Cell(slot: s[0], now: now, size: 72)
                Cell(slot: s[1], now: now, size: 72)
            }
        case .three:
            // Cells take whatever they're offered, so the split is set: 60/40.
            GeometryReader { g in
                VStack(spacing: 4) {
                    Cell(slot: s[0], now: now, size: 80).frame(height: (g.size.height - 4) * 0.6)
                    HStack(spacing: 4) {
                        Cell(slot: s[1], now: now, size: 40)
                        Cell(slot: s[2], now: now, size: 40)
                    }
                }
            }
        case .four:
            Grid(horizontalSpacing: 4, verticalSpacing: 4) {
                GridRow {
                    Cell(slot: s[0], now: now, size: 48)
                    Cell(slot: s[1], now: now, size: 48)
                }
                GridRow {
                    Cell(slot: s[2], now: now, size: 48)
                    Cell(slot: s[3], now: now, size: 48)
                }
            }
        case .radar:
            RadarView(now: now)
        case .hero:
            // One big, a pair split by a rule, two small along the bottom:
            // five numbers, no boxes, so each gets more room.
            GeometryReader { g in
                let h = g.size.height
                VStack(spacing: 0) {
                    Cell(slot: s[0], now: now, size: 84, units: units, boxed: false).frame(height: h * 0.42)
                    HStack(spacing: 0) {
                        Cell(slot: s[1], now: now, size: 46, units: units, boxed: false)
                        Rule().frame(width: 1).padding(.vertical, 6)
                        Cell(slot: s[2], now: now, size: 46, units: units, boxed: false)
                    }
                    .frame(height: h * 0.32)
                    Rule().frame(height: 1)
                    HStack(spacing: 0) {
                        Cell(slot: s[3], now: now, size: 34, units: units, boxed: false)
                        Cell(slot: s[4], now: now, size: 34, units: units, boxed: false)
                    }
                }
            }
        }
    }
}

/// The label small in the corner, the value as big as the cell allows,
/// centered.
private struct Rule: View {
    var body: some View { Rectangle().fill(Color.white.opacity(0.18)) }
}

private struct Cell: View {
    let slot: Slot
    let now: RunNow
    /// The largest the value gets; smaller when the cell is.
    let size: CGFloat
    var units = true
    /// In a rounded box (the grid layouts), or bare (hero).
    var boxed = true

    /// RunScreen.hrZoneColors: the heart rate in its zone's color.
    @Environment(\.hrZoneColors) private var zoneColors

    var body: some View {
        let f = slot.shown(now)
        let color: Color = f.warn ? .yellow
            : slot.field.isSpeed ? .green
            : slot.field == .heartRate ? (zoneColors ? f.zone.map(HRZone.color) ?? .red : .red)
            : slot.field.nearby ? f.rider.map(RiderColor.of) ?? .mint
            : slot.field.place ? .cyan
        : slot.field == .route ? .green : .white
        GeometryReader { g in
            // Without its unit a number has more width: let it grow.
            let fs = max(14, min(units ? size : size * 1.15, (g.size.height - (boxed ? 24 : 16)) * 0.95))
            VStack(spacing: 0) {
                Text(f.label ?? slot.field.short).font(.system(size: 10, weight: .semibold)).foregroundStyle(color.opacity(0.8))
                    .frame(maxWidth: .infinity, alignment: .leading)
                Spacer(minLength: 0)
                HStack(alignment: .firstTextBaseline, spacing: 2) {
                    if let a = f.arrow {
                        Arrow().fill(color).frame(width: fs * 0.5, height: fs * 0.6).rotationEffect(.degrees(a))
                            .alignmentGuide(.firstTextBaseline) { d in d[.bottom] }
                    }
                    Text(f.value).font(.system(size: fs, weight: .bold).monospacedDigit())
                        .minimumScaleFactor(0.25).lineLimit(1)
                    if units, !f.unit.isEmpty {
                        Text(f.unit).font(.system(size: max(10, fs * 0.2))).foregroundStyle(.secondary)
                            .lineLimit(1).fixedSize()
                    }
                }
                .foregroundStyle(color)
                .frame(maxWidth: .infinity)
                if let band = f.band {
                    RouteBand(pos: band).frame(height: 8).padding(.top, 2)
                } else if let note = f.note {
                    Text(note).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                        .minimumScaleFactor(0.7).frame(maxWidth: .infinity)
                }
                Spacer(minLength: 0)
            }
            .padding(boxed ? 6 : 3)
        }
        .opacity(f.dim ? 0.45 : 1)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(boxed ? 0.08 : 0)))
    }
}

/// Where the run is across a route's corridor (the Route field, #163):
/// the corridor green between its edges, the run a white tick; past an
/// edge the tick sits outside it.
struct RouteBand: View {
    /// Left edge -1, right edge 1.
    let pos: Double

    var body: some View {
        GeometryReader { g in
            let w = g.size.width, h = g.size.height
            // The corridor fills the middle 64%; beyond it is off route.
            let x = w / 2 + CGFloat(max(-1.5, min(1.5, pos))) * w * 0.32
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.15))
                Rectangle().fill(Color.green.opacity(0.45)).frame(width: w * 0.64).offset(x: w * 0.18)
                RoundedRectangle(cornerRadius: 1).fill(Color.white).frame(width: 3, height: h + 2).offset(x: x - 1.5)
            }
        }
    }
}

/// Near or past a route's edge, or just back on it (#163): a page of its
/// own, yellow, red or green, with a big arrow and the way to steer in
/// words ("Veer right", "Turn right"). It goes once the run is back on route.
struct RouteGuideView: View {
    let route: RouteNow
    let state: Guidance.State
    let heading: Double?

    var body: some View {
        let g = route.guidance
        let (bg, fg): (Color, Color) = switch state {
        case .near: (Color(red: 0.23, green: 0.16, blue: 0), .yellow)
        case .off: (Color(red: 0.36, green: 0.04, blue: 0.03), .white)
        case .on: (Color(red: 0.04, green: 0.23, blue: 0.09), .green)
        }
        ZStack {
            bg.ignoresSafeArea()
            VStack(spacing: 4) {
                if state == .on {
                    Image(systemName: "checkmark").font(.system(size: 64, weight: .heavy)).foregroundStyle(fg)
                    Text("Back on course").font(.headline)
                } else if let g {
                    Arrow().fill(fg).frame(width: 56, height: 68)
                        .rotationEffect(.degrees(route.turn(heading: heading) ?? 0))
                    Text(route.headline).font(.title3.bold()).foregroundStyle(fg)
                    let (v, u) = Geo.distance(g.edgeMeters)
                    Text(state == .off ? route.backIn.map { "Back on course in \(RouteNow.minutes($0)) · \(v) \(u) out" }
                         ?? "Off course, \(v) \(u) out · steer \(Int(g.back.rounded()) % 360)°"
                         : "Approaching edge \(v) \(u) · \(route.name)")
                        .font(.footnote).multilineTextAlignment(.center)
                    RouteBand(pos: g.pos).frame(height: 8).padding(.horizontal, 10).padding(.top, 4)
                }
            }
        }
        .allowsHitTesting(false)
    }
}

/// The guidance page (#163): the course, or an escort's place (#160).
struct GuideView: View {
    let screen: GuideScreen
    let heading: Double?

    var body: some View {
        switch screen {
        case .route(let r, let s): RouteGuideView(route: r, state: s, heading: heading)
        case .place(let p): PlaceGuideView(place: p, heading: heading)
        }
    }
}

/// An escort's place on the guidance page (Dustin 2026-12-24): blue with
/// an arrow at a place to go; yellow (in the way) or red (inside it) with
/// the way to steer from a place to avoid; green just after.
struct PlaceGuideView: View {
    let place: PlaceGuide
    let heading: Double?

    var body: some View {
        let (bg, fg): (Color, Color) = switch place.state {
        case .go: (Color(red: 0.02, green: 0.13, blue: 0.3), Color(red: 0.35, green: 0.7, blue: 1))
        case .ahead: (Color(red: 0.23, green: 0.16, blue: 0), .yellow)
        case .inside: (Color(red: 0.36, green: 0.04, blue: 0.03), .white)
        case .reached, .clear: (Color(red: 0.04, green: 0.23, blue: 0.09), .green)
        }
        ZStack {
            bg.ignoresSafeArea()
            VStack(spacing: 4) {
                Text("\(place.icon) \(place.from)").font(.footnote.bold()).foregroundStyle(.white.opacity(0.85)).lineLimit(1)
                if place.state == .reached || place.state == .clear {
                    Image(systemName: "checkmark").font(.system(size: 56, weight: .heavy)).foregroundStyle(fg)
                } else if let a = place.turn(heading: heading) {
                    Arrow().fill(fg).frame(width: 56, height: 68).rotationEffect(.degrees(a))
                } else {
                    Text(place.hint.symbol).font(.system(size: 52))
                }
                Text(place.headline).font(.title3.bold()).foregroundStyle(fg)
                    .multilineTextAlignment(.center).lineLimit(2).minimumScaleFactor(0.6)
                Text(place.words).font(.footnote).multilineTextAlignment(.center).lineLimit(2)
            }
            .padding(.horizontal, 6)
        }
        .allowsHitTesting(false)
    }
}

/// An escort's or crew-mate's message filling the screen (#164, #171), in the
/// color the escort picked. One asking for an acknowledgement stays until
/// a tap (or, on the watch, a turn of the crown); others go after a minute,
/// or sooner the same way. Either way it says how (Dustin 2026-12-24: one
/// couldn't be put away). The crown needs focus, which the pages under it
/// would otherwise keep.
struct HintView: View {
    let hint: HintNow
    let heading: Double?
    var course: Double? = nil
    var dismiss: () -> Void = {}
    #if os(watchOS)
    @State private var crown = 0.0
    @FocusState private var focused: Bool
    #endif

    var body: some View {
        let h = hint.hint
        let (r, g, b) = h.tint.rgb
        let fg: Color = h.tint.darkText ? .black : .white
        let card = ZStack {
            Color(red: r, green: g, blue: b).ignoresSafeArea()
            VStack(spacing: 4) {
                Text("\(hint.icon) \(hint.from)").font(.footnote.bold()).foregroundStyle(fg.opacity(0.85)).lineLimit(1)
                if let bearing = hint.bearing, h.arrow {
                    Arrow().fill(fg).frame(width: 52, height: 64)
                        .rotationEffect(.degrees(Radar.turn(bearing, heading: course ?? heading)))
                } else {
                    Text(h.symbol).font(.system(size: 52))
                }
                Text(h.title).font(.system(size: 26, weight: .heavy)).foregroundStyle(fg)
                    .multilineTextAlignment(.center).lineLimit(3).minimumScaleFactor(0.6)
                if let d = hint.distance {
                    Text(d).font(.footnote).foregroundStyle(fg)
                }
                #if os(watchOS)
                let how = h.needsAck ? "Tap or turn the crown" : "Tap or turn the crown to close"
                #else
                let how = h.needsAck ? "Tap to acknowledge" : "Tap to close"
                #endif
                Text(how).font(.caption.bold()).foregroundStyle(fg)
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(Capsule().fill(Color.black.opacity(h.needsAck ? 0.3 : 0.18)))
                    .padding(.top, 4)
            }
            .padding(.horizontal, 6)
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: dismiss)
        #if os(watchOS)
        // A turn of the crown acknowledges: easier than a tap with wet hands.
        card
            .focusable()
            .focused($focused)
            .digitalCrownRotation($crown, from: -1000, through: 1000, sensitivity: .low, isContinuous: true)
            .onChange(of: crown) { _, c in
                if abs(c) > 3 {
                    crown = 0
                    dismiss()
                }
            }
            // Asking once on appear can be too early (#252): the run pages
            // underneath would keep the crown, so a turn would turn their pages
            // instead of putting this away, and with Water Lock on there's no tap
            // to put it right. Ask at once and again for a couple of seconds; the
            // next message (a new view or the same one) starts over.
            .task(id: hint.hint.id) {
                crown = 0
                focused = true
                for _ in 0..<8 {
                    try? await Task.sleep(for: .milliseconds(250))
                    guard !Task.isCancelled else { return }
                    focused = true
                }
            }
        #else
        card
        #endif
    }
}

extension RunNow {
    /// Made-up values for the editor's preview: a fast run 42 minutes in.
    static func sample(_ date: Date = Date()) -> RunNow {
        var n = RunNow(now: date, started: date.addingTimeInterval(-(42 * 60 + 17)), heartRate: 148, heartRateAt: date,
                       speed: 7.6, max5: 8.67, best: 9.67, meters: 12_400, windTop: WindAt("Kīhei", avg: 18, dir: 345, age: 120),
                       windEnd: WindAt("Wailea", avg: 14, dir: 5, age: 300),
                       sharing: true, liveSentAt: date.addingTimeInterval(-4), lastFixAt: date, accuracy: 3)
        n.heading = 312
        n.hrZones = [108, 126, 144, 162]  // 148 is zone 4
        n.eta = Eta(name: "Wailea", meters: 3_200, kmh: 19.2, minutes: 10)
        n.nearbyAt = date
        n.onFoilMeters = 10_660  // 86%
        n.paddleUps = 3
        // Off Kanaha: the editor's preview of Land and Beach.
        n.whereabouts = Whereabouts(lat: 20.912, lon: -156.43, land: Land.bundled(), beaches: Beach.all)
        n.route = RouteNow(name: "Maliko to Harbor",
                           guidance: Guidance(state: .on, side: .left, edgeMeters: 240, pos: -0.3, along: 0.4, back: 290),
                           course: 300)
        n.nearby = [OutRow(rider: "walter", session: "a", meters: 420, bearing: 340, age: 12),
                    OutRow(rider: "apphia", session: "b", meters: 780, bearing: 250, age: 130),
                    OutRow(rider: "swift-honu", session: "c", meters: 2300, bearing: 300, age: 8)]
        return n
    }
}

extension HRZone {
    static func color(_ zone: Int) -> Color {
        let c = rgb[max(0, min(zone, rgb.count - 1))]
        return Color(red: c.0, green: c.1, blue: c.2)
    }
}

private struct HRZoneColorsKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// RunScreen.hrZoneColors, for the run pages' cells.
    var hrZoneColors: Bool {
        get { self[HRZoneColorsKey.self] }
        set { self[HRZoneColorsKey.self] = newValue }
    }
}

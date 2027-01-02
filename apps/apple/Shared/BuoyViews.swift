import CoreLocation
import DwpFeed
import DwpUI
import SwiftUI

// Buoys, shared by the watch app and the iPhone app (dwp #87): every view
// leads with the dominant swell (height, period, direction), then kJ and
// whether it's building, then the spectrum. Every reading shows its age.

/// The web's direction colors (d3.interpolateSinebow over 0-360°,
/// web/lib/components/spectrum.js directionColor), so a swell is the same
/// color here as on downwind.pro.
func directionColor(_ deg: Int) -> Color {
    let t = (0.5 - Double((deg % 360 + 360) % 360) / 360) * Double.pi
    func c(_ x: Double) -> Double { let s = sin(x); return s * s }
    return Color(red: c(t), green: c(t + Double.pi / 3), blue: c(t + 2 * Double.pi / 3))
}

extension SwellTrend {
    var color: Color {
        switch self {
        case .up: return .green
        case .down: return .orange
        case .steady: return .secondary
        }
    }
}

enum BuoyText {
    /// "8.9 ft 14 s NW 309°". Number and unit are joined by a no-break
    /// space so a wrapped line never splits "14 s".
    static func line(_ h: Double?, _ p: Double?, _ d: Int?) -> String {
        [h.map { String(format: "%.1f\u{00A0}ft", $0) }, p.map { "\(Int($0.rounded()))\u{00A0}s" },
         d.map { "\(Compass.name($0)) \($0)°" }]
            .compactMap { $0 }.joined(separator: " ")
    }

    static func dominant(_ b: Buoy) -> String { line(b.heightFt, b.period, b.dir) }
}

/// A colored dot for a direction.
struct DirDot: View {
    let dir: Int?
    var size: CGFloat = 8

    var body: some View {
        Circle().fill(dir.map(directionColor) ?? .secondary).frame(width: size, height: size)
    }
}

/// "2172 kJ ↓", the arrow colored by the trend.
struct KJLabel: View {
    let buoy: Buoy

    var body: some View {
        if let kj = buoy.kj {
            HStack(spacing: 2) {
                Text("\(kj) kJ").foregroundStyle(.yellow)
                if let t = buoy.swellTrend, t != .steady { Text(t.arrow).foregroundStyle(t.color) }
            }
        }
    }
}

/// "↓ dropping · 3364 kJ 6 h ago"
struct TrendLine: View {
    let buoy: Buoy

    var body: some View {
        if let t = buoy.swellTrend {
            Text([("\(t.arrow) \(t.word)"), buoy.kjThen.map { "\($0) kJ 6 h ago" }]
                .compactMap { $0 }.joined(separator: " · "))
                .foregroundStyle(t.color)
        }
    }
}

// MARK: - Spectrum

/// Energy by period, long periods on the left, each bar colored by the
/// direction its energy comes from (the web's spectrum, frequency axis).
struct SpectrumBars: View {
    let spectrum: Spectrum
    var axis = false

    private static let ticks: [Double] = [20, 14, 10, 7, 5]
    private static let axisHeight: CGFloat = 12

    var body: some View {
        let bins = spectrum.parsed
        let lo = Spectrum.freqRange.lowerBound, hi = Spectrum.freqRange.upperBound
        let top = max(bins.map(\.energy).max() ?? 0, 1e-9)
        VStack(spacing: 2) {
            Canvas { ctx, size in
                guard !bins.isEmpty else { return }
                let step = bins.count > 1 ? (bins[1].freq - bins[0].freq) : 0.005
                for b in bins {
                    let x0 = (b.freq - step / 2 - lo) / (hi - lo) * size.width
                    let w = max(step / (hi - lo) * size.width - 1, 1)
                    let h = b.energy / top * size.height
                    ctx.fill(Path(CGRect(x: x0, y: size.height - h, width: w, height: h)),
                             with: .color(directionColor(b.dir)))
                }
                ctx.fill(Path(CGRect(x: 0, y: size.height - 0.5, width: size.width, height: 0.5)),
                         with: .color(.secondary.opacity(0.6)))
            }
            if axis {
                GeometryReader { g in
                    ForEach(Self.ticks, id: \.self) { p in
                        Text(p == Self.ticks.first ? "\(Int(p)) s" : "\(Int(p))")
                            .font(.system(size: 9)).foregroundStyle(.secondary)
                            .fixedSize()
                            .position(x: (1 / p - lo) / (hi - lo) * g.size.width, y: Self.axisHeight / 2)
                    }
                }
                .frame(height: Self.axisHeight)
            }
        }
        .accessibilityLabel("Spectrum")
    }
}

// MARK: - Rows and lists

/// One buoy in a list: name and kJ with its trend, the dominant swell, its
/// age, and (when there's room) a small spectrum. Offline: says since when.
struct BuoyRow: View {
    let buoy: Buoy
    let now: Date
    var spectrum = true

    var body: some View {
        if buoy.isOffline(now: now) {
            HStack {
                Text(buoy.label).font(.footnote.weight(.semibold))
                Spacer()
                Text(buoy.stamp.map { "offline since \(Freshness.ago($0, now: now))" } ?? "offline")
                    .font(.footnote).foregroundStyle(WindClass.nogo.color)
            }
        } else {
            VStack(alignment: .leading, spacing: 1) {
                HStack(alignment: .firstTextBaseline) {
                    Text(buoy.label).font(.footnote.weight(.semibold))
                    Spacer()
                    KJLabel(buoy: buoy).font(.footnote.weight(.semibold))
                }
                HStack(spacing: 4) {
                    DirDot(dir: buoy.dir)
                    Text(BuoyText.dominant(buoy)).font(.footnote)
                }
                if let stamp = buoy.stamp {
                    HStack(spacing: 0) {
                        Text(Freshness.agoAndClock(stamp, now: now))
                        if let t = buoy.swellTrend, t != .steady {
                            Text(" · \(t.word)").foregroundStyle(t.color)
                        }
                    }
                    .font(.caption2).foregroundStyle(.secondary)
                }
                if spectrum, let s = buoy.spectrum {
                    SpectrumBars(spectrum: s).frame(height: 24).padding(.top, 2)
                }
            }
        }
    }
}

/// Every live buoy (buoys.json), offline ones last; tap one for its page.
struct BuoyList: View {
    @EnvironmentObject var store: Store
    let now: Date

    var body: some View {
        let all = store.buoys?.buoys ?? []
        let live = all.filter { !$0.isOffline(now: now) }, off = all.filter { $0.isOffline(now: now) }
        VStack(alignment: .leading, spacing: 8) {
            if all.isEmpty {
                Text(store.loading ? "Loading buoys…" : "No buoy data yet").foregroundStyle(.secondary)
            }
            ForEach(live + off) { b in
                NavigationLink {
                    BuoyPage(site: b.site)
                } label: {
                    BuoyRow(buoy: b, now: now).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .opens("buoy:\(b.site)")
                #if os(iOS)
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 12).fill(Color(.secondarySystemBackground)))
                #else
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 12).fill(Color.gray.opacity(0.2)))
                #endif
            }
        }
    }
}

/// The Buoys screen: the list, scrolling, with its own clock for ages.
struct BuoysScreen: View {
    var body: some View {
        TimelineView(.periodic(from: .now, by: 10)) { tl in
            ScrollView {
                BuoyList(now: tl.date).padding(.horizontal, SpotPage.inset)
            }
        }
        .navigationTitle("Buoys")
    }
}

// MARK: - A buoy's page

/// One buoy: the dominant swell big, kJ and its trend, the spectrum, the
/// last 24 h of kJ, its swells; on the phone a link to its web page.
/// Reads the buoy from the store by site, so it stays current.
struct BuoyPage: View {
    @EnvironmentObject var store: Store
    @StateObject private var compass = HeadingWatch()
    @AppStorage("buoy-rose-north-up") private var roseNorthUp = false
    let site: String

    var body: some View { screenBody.screenName("buoy:\(site)") }

    @ViewBuilder private var screenBody: some View {
        TimelineView(.periodic(from: .now, by: 10)) { tl in
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    if let b = store.buoys?.buoy(site) {
                        content(b, now: tl.date)
                    } else {
                        ProgressView()
                    }
                }
                .padding(.horizontal, SpotPage.inset)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .navigationTitle(store.buoys?.buoy(site)?.label ?? "Buoy")
        // The compass and position run only while the page is up.
        .onAppear { compass.start() }
        .onDisappear { compass.stop() }
    }

    @ViewBuilder
    private func content(_ b: Buoy, now: Date) -> some View {
        #if os(iOS)
        if let w = b.where { Text(w).font(.footnote).foregroundStyle(.secondary) }
        #endif
        // Buoys report every 30-60 min and reach us hours late: an age, not a warning.
        if let stamp = b.stamp {
            Text(Freshness.agoAndClock(stamp, now: now)).font(.caption2).foregroundStyle(.secondary)
        }
        if let from = BuoyFrom(b, from: compass.position) {
            #if os(watchOS)
            BuoyFromLine(from: from, heading: compass.heading, long: false)
            #else
            BuoyFromLine(from: from, heading: compass.heading)
            #endif
        }
        if b.isOffline(now: now) {
            Text(b.stamp.map { "Offline since \(Freshness.ago($0, now: now))" } ?? "Offline")
                .foregroundStyle(WindClass.nogo.color)
            watchForecast(b, now: now)
        } else {
            HStack(spacing: 6) {
                DirDot(dir: b.dir, size: 12)
                Text(BuoyText.line(b.heightFt, b.period, nil))
                    .font(.system(size: big, weight: .semibold, design: .rounded))
            }
            HStack(spacing: 4) {
                if let d = b.dir { Text("\(Compass.name(d)) \(d)°") }
                if let kj = b.kj { Text("· \(kj) kJ").foregroundStyle(.yellow) }
            }
            .font(.footnote)
            TrendLine(buoy: b).font(.footnote.weight(.semibold))
            watchForecast(b, now: now)
            if let s = b.spectrum {
                Divider()
                Text("Spectrum").font(.headline)
                SpectrumBars(spectrum: s, axis: true).frame(height: spectrumHeight)
                Text("as of \(FeedTime.clock(s.stamp))").font(.caption2).foregroundStyle(.secondary)
            }
            if let h = b.kjHistory, h.count > 1 {
                Divider()
                Text("kJ, last 24 h").font(.headline)
                Sparkline(h.map { Double($0.kj) }, color: .yellow).frame(height: kjHeight)
                HStack {
                    Text(FeedTime.clock(h[0].stamp))
                    Spacer()
                    Text("\(h.map(\.kj).min() ?? 0)–\(h.map(\.kj).max() ?? 0) kJ")
                    Spacer()
                    Text("now")
                }
                .font(.caption2).foregroundStyle(.secondary)
            }
            if !b.otherSwells.isEmpty {
                Divider()
                Text("Swells").font(.headline)
                ForEach(b.otherSwells, id: \.self) { s in
                    HStack(spacing: 4) {
                        DirDot(dir: s.dir)
                        Text(BuoyText.line(s.heightFt, s.period, s.dir))
                        if let kj = s.kj { Text("(\(kj) kJ)").foregroundStyle(.secondary) }
                    }
                    .font(.footnote)
                }
            }
            let rose = BuoyRose.swells(b)
            if !rose.isEmpty {
                Divider()
                Text("Rose").font(.headline)
                let from = BuoyFrom(b, from: compass.position)
                // Tap the rose to switch between compass-turned and north-up.
                let heading = roseNorthUp ? nil : compass.heading
                BuoyRose(swells: rose, heading: heading, labels: roseLabels, buoy: from)
                    .frame(maxWidth: roseSize)
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                    .onTapGesture { roseNorthUp.toggle() }
                    .accessibilityIdentifier("buoy-rose")
                    .accessibilityAddTraits(.isButton)
                FacingLine(heading: heading, buoy: from)
            }
        }
        #if os(iOS)
        // The model's forecast at the buoy, offline or not (phone only: the watch's buoy pages stay small).
        if let f = b.forecast {
            Divider()
            SwellForecastSection(swell: f, now: now)
        }
        if let url = URL(string: "https://downwind.pro/buoy/\(b.site).html") {
            Link("Full page on downwind.pro", destination: url).font(.footnote).padding(.top, 8)
        }
        #endif
    }

    /// The watch's forecast, under the reading (the phone's full section is further down).
    @ViewBuilder
    private func watchForecast(_ b: Buoy, now: Date) -> some View {
        #if os(watchOS)
        if let f = b.forecast, !f.days.isEmpty {
            Divider()
            SwellForecastBrief(swell: f, now: now)
        }
        #endif
    }

    #if os(watchOS)
    private let big: CGFloat = 24, spectrumHeight: CGFloat = 60, kjHeight: CGFloat = 36
    private let roseSize: CGFloat = 170, roseLabels = false
    #else
    private let big: CGFloat = 34, spectrumHeight: CGFloat = 140, kjHeight: CGFloat = 80
    private let roseSize: CGFloat = 300, roseLabels = true
    #endif
}

// MARK: - A spot page's buoys

/// A spot page's buoys (Maliko's): each a row with kJ, trend and spectrum
/// (from buoys.json when it has the buoy), tapping through to its page.
struct SwellSection: View {
    @EnvironmentObject var store: Store
    let buoys: [Buoy]
    let now: Date

    var body: some View {
        Text("Swell").font(.headline)
        ForEach(buoys) { b in
            // The fuller buoys.json entry when it's as new as the spot file's.
            let full = store.buoys?.buoy(b.site).flatMap { f -> Buoy? in (f.stamp ?? "") >= (b.stamp ?? "") ? f : nil }
            if let full {
                NavigationLink {
                    BuoyPage(site: b.site)
                } label: {
                    BuoyRow(buoy: full, now: now).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .opens("buoy:\(b.site)")
            } else {
                BuoyRow(buoy: b, now: now)
            }
        }
    }
}

// MARK: - Rose

/// Which way the device faces (degrees from true north) and where it is,
/// while a buoy page is on screen. Heading nil without a compass (the
/// Simulator) or until it settles, and the rose stays north-up; position
/// nil without one (or no permission), and there's no arrow to the buoy.
@MainActor
final class HeadingWatch: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published private(set) var heading: Double?
    @Published private(set) var position: (lat: Double, lon: Double)?
    private let compass = CLLocationManager()

    override init() {
        super.init()
        compass.delegate = self
        compass.headingFilter = 5
        // Buoys are kilometers away: a coarse fix, rarely, is plenty.
        compass.desiredAccuracy = kCLLocationAccuracyKilometer
        compass.distanceFilter = 500
    }

    func start() {
        if CLLocationManager.headingAvailable() { compass.startUpdatingHeading() }
        switch compass.authorizationStatus {
        case .notDetermined: compass.requestWhenInUseAuthorization()
        case .denied, .restricted: break
        default: compass.startUpdatingLocation()
        }
    }

    func stop() {
        compass.stopUpdatingHeading()
        compass.stopUpdatingLocation()
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        MainActor.assumeIsolated {
            let s = manager.authorizationStatus
            if s == .authorizedWhenInUse || s == .authorizedAlways { manager.startUpdatingLocation() }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        MainActor.assumeIsolated {
            guard let l = locations.last else { return }
            position = (l.coordinate.latitude, l.coordinate.longitude)
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateHeading h: CLHeading) {
        MainActor.assumeIsolated {
            guard h.headingAccuracy >= 0 else { return }
            heading = h.trueHeading >= 0 ? h.trueHeading : h.magneticHeading
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {}
}

/// The swells as arrows coming in from their directions, distance out by
/// period (rings at 5, 10, 15 s, more if needed), width by kJ, colored by
/// direction (as the spectrum). Turned so up is the way the device faces,
/// with only a small grey N for north; north-up without a heading.
struct BuoyRose: View {
    let swells: [Swell]
    let heading: Double?
    var labels = true
    /// Where the buoy is from here: a blue marker on the rim, with its distance.
    var buoy: BuoyFrom? = nil

    var body: some View {
        Canvas { ctx, size in
            let s = min(size.width, size.height)
            let c = CGPoint(x: size.width / 2, y: size.height / 2)
            let r = s / 2 - 14
            let ringMax = max(15, ((swells.map(\.period).max() ?? 0) / 5).rounded(.up) * 5)
            let scale = r / ringMax
            let up = heading ?? 0
            func pt(_ deg: Double, _ d: Double) -> CGPoint {
                let t = (deg - up) * .pi / 180
                return CGPoint(x: c.x + d * sin(t), y: c.y - d * cos(t))
            }
            for ring in stride(from: 5.0, through: ringMax, by: 5) {
                let rr = ring * scale
                ctx.stroke(Path(ellipseIn: CGRect(x: c.x - rr, y: c.y - rr, width: 2 * rr, height: 2 * rr)),
                           with: .color(.white.opacity(0.12)), lineWidth: 1)
                if labels {
                    ctx.draw(Text("\(Int(ring))s").font(.system(size: 9)).foregroundColor(.gray),
                             at: CGPoint(x: c.x + 10, y: c.y - rr + 7))
                }
            }
            // North: a short tick and a small grey N, nothing louder.
            var tick = Path()
            tick.move(to: pt(0, r - 2))
            tick.addLine(to: pt(0, r + 2))
            ctx.stroke(tick, with: .color(.gray), lineWidth: 1.5)
            ctx.draw(Text("N").font(.system(size: labels ? 10 : 9)).foregroundColor(.gray), at: pt(0, r + 9))
            // The way the device faces, when the compass says.
            if heading != nil {
                var mark = Path()
                mark.move(to: CGPoint(x: c.x - 4, y: 1))
                mark.addLine(to: CGPoint(x: c.x + 4, y: 1))
                mark.addLine(to: CGPoint(x: c.x, y: 7))
                mark.closeSubpath()
                ctx.fill(mark, with: .color(.gray.opacity(0.7)))
            }
            let top = Double(swells.compactMap(\.kj).max() ?? 1)
            // Biggest last, on top.
            for sw in swells.sorted(by: { ($0.kj ?? 0) < ($1.kj ?? 0) }) {
                let from = pt(Double(sw.dir), sw.period * scale)
                let to = pt(Double(sw.dir), max(sw.period * scale - r * 0.45, sw.period * scale / 2))
                let w = 2 + 5 * sqrt(Double(sw.kj ?? 0) / max(top, 1))
                let a = atan2(to.y - from.y, to.x - from.x), head = w * 2.2
                var line = Path()
                line.move(to: from)
                line.addLine(to: CGPoint(x: to.x - cos(a) * head * 0.6, y: to.y - sin(a) * head * 0.6))
                let color = directionColor(sw.dir)
                ctx.stroke(line, with: .color(color), style: StrokeStyle(lineWidth: w, lineCap: .round))
                var tip = Path()
                tip.move(to: to)
                tip.addLine(to: CGPoint(x: to.x - cos(a - 0.5) * head, y: to.y - sin(a - 0.5) * head))
                tip.addLine(to: CGPoint(x: to.x - cos(a + 0.5) * head, y: to.y - sin(a + 0.5) * head))
                tip.closeSubpath()
                ctx.fill(tip, with: .color(color))
                if labels {
                    ctx.draw(Text("\(String(format: "%.1f", sw.heightFt))′ \(Int(sw.period.rounded()))s")
                                .font(.system(size: 10)).foregroundColor(.white),
                             at: pt(Double(sw.dir), sw.period * scale + 12))
                }
            }
            if let buoy {
                let m = pt(buoy.bearing, r)
                var diamond = Path()
                diamond.move(to: CGPoint(x: m.x, y: m.y - 6))
                diamond.addLine(to: CGPoint(x: m.x + 6, y: m.y))
                diamond.addLine(to: CGPoint(x: m.x, y: m.y + 6))
                diamond.addLine(to: CGPoint(x: m.x - 6, y: m.y))
                diamond.closeSubpath()
                ctx.fill(diamond, with: .color(.blue))
                if labels {
                    ctx.draw(Text(buoy.distance).font(.system(size: 10)).foregroundColor(.blue),
                             at: pt(buoy.bearing, r - 16))
                }
            }
            ctx.fill(Path(ellipseIn: CGRect(x: c.x - 2, y: c.y - 2, width: 4, height: 4)), with: .color(.gray))
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityLabel("Swell rose")
    }

    /// The swells to draw: the buoy's swells past the whole sea, else its dominant one.
    static func swells(_ b: Buoy) -> [Swell] {
        if !b.otherSwells.isEmpty { return b.otherSwells }
        guard let h = b.heightFt, let p = b.period, let d = b.dir else { return [] }
        return [Swell(heightFt: h, period: p, dir: d, kj: b.kj)]
    }
}

/// Where a buoy is from the device: distance and bearing.
struct BuoyFrom {
    let meters: Double
    let bearing: Double

    init?(_ b: Buoy, from p: (lat: Double, lon: Double)?) {
        guard let p, let lat = b.lat, let lon = b.lon else { return nil }
        meters = Geo.meters(p.lat, p.lon, lat, lon)
        bearing = Geo.bearing(p.lat, p.lon, lat, lon)
    }

    /// "200 km"
    var distance: String { let (n, u) = Geo.distance(meters); return "\(n) \(u)" }
}

/// A small blue arrow pointing at the buoy (turned with the compass), its
/// distance and which way it is: "➤ 200 km WNW 295° from you".
struct BuoyFromLine: View {
    let from: BuoyFrom
    let heading: Double?
    var long = true

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "location.north.fill")
                .foregroundStyle(.blue)
                .rotationEffect(.degrees(from.bearing - (heading ?? 0)))
            Text(from.distance).fontWeight(.semibold)
            Text(long ? "\(Geo.compass(from.bearing)) \(Int(from.bearing.rounded()) % 360)° from you"
                      : Geo.compass(from.bearing))
                .foregroundStyle(.secondary)
        }
        .font(.footnote)
    }
}

/// "▲ facing NE 40°", or that the rose is north-up.
struct FacingLine: View {
    let heading: Double?
    var buoy: BuoyFrom? = nil

    var body: some View {
        Text([heading.map { h in
            let d = Int(h.rounded()) % 360
            return "▲ facing \(Compass.name(d)) \(d)°"
        } ?? "North up", buoy.map { "◆ buoy \($0.distance) \(Geo.compass($0.bearing))" }]
            .compactMap { $0 }.joined(separator: " · "))
        .font(.caption2).foregroundStyle(.secondary)
        .frame(maxWidth: .infinity)
    }
}

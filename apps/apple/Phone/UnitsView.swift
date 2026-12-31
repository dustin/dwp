import DwpFeed
import SwiftUI

/// You → Units (dwp #255, like the Android phone's UnitsScreen.kt): how
/// numbers read for you, on this phone, your watch and downwind.pro once
/// you're signed in there. A preview at the top, then each kind's choices.
/// Best km is always a kilometer.
struct UnitsView: View {
    @EnvironmentObject var runs: Runs

    private static let rows: [(String, String)] = [
        ("wind", "Wind"), ("speed", "Speed"), ("distance", "Distance"), ("height", "Waves and tides"),
        ("temperature", "Temperature"), ("clock", "Clock"), ("date", "Dates"),
    ]

    /// One line for You: "kn · km/h · km · ft · °C · 24-hour · 2026-12-31".
    static func summary(_ u: Units) -> String {
        [u.windLabel, u.speedLabel, u.distanceLabel, u.heightLabel, u.temperatureLabel,
         Units.names["clock"]![u.clock]!, Units.names["date"]![u.date]!].joined(separator: " · ")
    }

    var body: some View { screenBody.screenName("units") }

    @ViewBuilder private var screenBody: some View {
        let u = runs.units
        let t = 1_798_763_400.0 // 2026-12-31 14:30 in Hawaii
        List {
            Section {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Kihei \(u.wind(18, 24, 345))").font(.headline)
                    Text("\(u.distance(9800)) · \(u.speed(13.2)) · pace \(u.pace(13.2)) · best km 3:41")
                    Text("Water \(u.temperature(24.8)) · swell \(u.height(4.5))")
                    Text("\(u.date(t)) \(u.clock(t))").foregroundStyle(.secondary)
                }
                .font(.subheadline)
            }
            ForEach(Self.rows, id: \.0) { kind, label in
                Section(label) {
                    Picker(label, selection: Binding(
                        get: { u[kind] ?? "" },
                        set: { runs.setUnits(u.with(kind, $0)) }
                    )) {
                        ForEach(Units.choices[kind]!, id: \.self) { v in
                            Text(Units.names[kind]![v]!).tag(v)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
            }
            Section {
                if !u.isDefault {
                    Button("Back to the usual units") { runs.setUnits(Units()) }
                }
            } footer: {
                Text("Kept for you on this phone, your watch and downwind.pro once you're signed in there. Best km is always a kilometer.")
            }
        }
        .navigationTitle("Units")
    }
}

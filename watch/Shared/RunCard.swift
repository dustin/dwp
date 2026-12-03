import DwpFeed
import DwpUI
import SwiftUI

/// Who's going today and my own say: I'm going (at a time), then did you go,
/// then how was it out of 10. On the pick page and each spot page. My taps
/// show at once; the counts come back with the next feed.
struct RunCard: View {
    @EnvironmentObject var runs: Runs
    let spot: Spot
    let people: People?
    /// Where the time picker starts for a new run: the pick's window, say.
    var suggest: String?
    let now: Date

    @State private var sheet: Sheet?

    enum Sheet: Identifiable {
        case going(MyRun?), went, rate(MyRun)

        var id: String {
            switch self {
            case .going(let m): return "going \(m?.run ?? "")"
            case .went: return "went"
            case .rate(let m): return "rate \(m.run)"
            }
        }
    }

    var body: some View {
        let mine = runs.mine(spot: spot, now: now)
        VStack(alignment: .leading, spacing: 4) {
            Text("Runs today").font(.headline)
            let crowd = people?.runs ?? []
            if crowd.isEmpty {
                Text("Nobody's said yet").font(.footnote).foregroundStyle(.secondary)
            }
            ForEach(crowd) { r in Text(Self.line(r)).font(.footnote) }
            ForEach(mine) { m in MyRunRow(run: m, now: now, sheet: $sheet) }
            HStack {
                Button(mine.contains { $0.at != nil && $0.outcome == nil } ? "Another" : "I'm going") {
                    sheet = .going(nil)
                }
                Button("I went") { sheet = .went }
            }
            .font(.footnote)
        }
        .sheet(item: $sheet) { s in
            switch s {
            case .going(let old):
                TimeSheet(title: "Starting at", times: RunClock.quarters(from: RunClock.minutes(now) - 30, to: 19 * 60),
                          start: old?.at ?? suggest) { at in
                    runs.going(spot, at: at, from: old, now: now)
                    sheet = nil
                }
            case .went:
                TimeSheet(title: "Started at", times: RunClock.quarters(from: 5 * 60, to: RunClock.minutes(now)),
                          start: nil) { at in
                    runs.went(spot, at: at, now: now)
                    sheet = nil
                }
            case .rate(let m):
                RateSheet(start: m.score ?? 7) { score in
                    runs.record(.rate, run: m.run, score: score)
                    sheet = nil
                }
            }
        }
    }

    /// "10:00 · going 10:30 ×2 · went 1 · 7.5/10 (2) · unknown: going 10:45":
    /// known riders first, then devices nobody has linked yet.
    static func line(_ r: PeopleRun) -> String {
        let known = Tally(going: r.going, went: r.went, didntGo: r.didntGo, rated: r.rated).summary
        let unknown = r.unknown?.summary ?? ""
        return ([String(format: "%02d:00", r.hour)] + [known].filter { !$0.isEmpty }
                + (unknown.isEmpty ? [] : ["unknown: " + unknown])).joined(separator: " · ")
    }
}

/// One of my runs and what's next for it.
struct MyRunRow: View {
    @EnvironmentObject var runs: Runs
    let run: MyRun
    let now: Date
    @Binding var sheet: RunCard.Sheet?

    var body: some View {
        let started = run.at.flatMap(RunClock.minutes).map { RunClock.minutes(now) >= $0 } ?? true
        VStack(alignment: .leading, spacing: 2) {
            switch (run.outcome, run.at) {
            case (nil, let at?) where !started:
                Text("You're going at \(at)").font(.footnote.weight(.semibold))
                HStack {
                    Button("Change") { sheet = .going(run) }
                    Button("Not going") { runs.record(.notGoing, run: run.run) }
                }
            case (nil, _):
                Text("Did you go\(run.at.map { " at \($0)" } ?? "")?").font(.footnote.weight(.semibold))
                HStack {
                    Button("Went") { runs.record(.went, run: run.run) }
                    Button("Didn't") { runs.record(.didntGo, run: run.run) }
                }
            case (.went?, _):
                if let score = run.score {
                    Text(String(format: "You went at %02d, %d/10", run.hour, score)).font(.footnote.weight(.semibold))
                    Button("Change rating") { sheet = .rate(run) }
                } else {
                    Text("How was it?").font(.footnote.weight(.semibold))
                    Button("Rate it") { sheet = .rate(run) }
                }
                Button("Undo \"went\"") { runs.undo(run) }
            default:
                Text(String(format: "You didn't go at %02d", run.hour)).font(.footnote)
                HStack {
                    Button("Went after all") { runs.record(.went, run: run.run) }
                    Button("Undo") { runs.undo(run) }
                }
            }
        }
        .font(.footnote)
        .buttonStyle(.bordered)
    }
}

/// A start time in quarter hours (the crown turns it on the watch).
struct TimeSheet: View {
    let title: String
    let times: [String]
    let start: String?
    let done: (String) -> Void
    @State private var picked = ""

    var body: some View {
        VStack {
            Text(title).font(.headline)
            if times.isEmpty {
                Text("No times left today").foregroundStyle(.secondary)
            } else {
                Picker(title, selection: $picked) {
                    ForEach(times, id: \.self) { Text($0).tag($0) }
                }
                .pickerStyle(.wheel)
                .labelsHidden()
                Button("Done") { done(picked) }.buttonStyle(.borderedProminent)
            }
        }
        .padding()
        .onAppear {
            picked = start.flatMap { s in times.contains(s) ? s : nil } ?? times.first ?? ""
        }
    }
}

/// How was it, 0–10.
struct RateSheet: View {
    let start: Int
    let done: (Int) -> Void
    @State private var score = 7

    var body: some View {
        VStack {
            Text("How was it?").font(.headline)
            Picker("Out of 10", selection: $score) {
                ForEach(0...10, id: \.self) { Text("\($0)/10").tag($0) }
            }
            .pickerStyle(.wheel)
            .labelsHidden()
            Button("Done") { done(score) }.buttonStyle(.borderedProminent)
        }
        .padding()
        .onAppear { score = start }
    }
}

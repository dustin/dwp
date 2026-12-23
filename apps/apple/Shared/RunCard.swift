import DwpFeed
import DwpUI
import SwiftUI

/// Who's going today and my own say: I'm going (at a time), and once a
/// recorded run has made it a went (#71), how was it out of 10. On the pick page and each spot page. My taps
/// show at once; the counts come back with the next feed.
struct RunCard: View {
    @EnvironmentObject var runs: Runs
    @ObservedObject private var alerts = LiveAlerts.shared
    let spot: Spot
    let counts: Counts?
    /// Where the time picker starts for a new run: the pick's window, say.
    var suggest: String?
    let now: Date

    @State private var sheet: Sheet?

    enum Sheet: Identifiable {
        case going(MyRun?), rate(MyRun)

        var id: String {
            switch self {
            case .going(let m): return "going \(m?.run ?? "")"
            case .rate(let m): return "rate \(m.run)"
            }
        }
    }

    var body: some View {
        let mine = runs.mine(spot: spot, now: now)
        VStack(alignment: .leading, spacing: 4) {
            Text("Runs today").font(.headline)
            let crowd = counts?.runs ?? []
            if crowd.isEmpty {
                Text("Nobody's said yet").font(.footnote).foregroundStyle(.secondary)
            }
            ForEach(crowd) { r in Text(Self.line(r, crew: alerts.crewRiders)).font(.footnote) }
            ForEach(mine) { m in MyRunRow(run: m, now: now, sheet: $sheet) }
            Button(mine.contains { $0.at != nil && $0.outcome == nil } ? "Another" : "I'm going") {
                sheet = .going(nil)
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
            case .rate(let m):
                RateSheet(start: m.score ?? 7) { score in
                    runs.record(.rate, run: m.run, score: score)
                    sheet = nil
                }
            }
        }
    }

    /// "10:00 · W A +3 going · went W +2 · 7.3/10": riders from my crews
    /// by initial in the crew color, everyone else a number (#95).
    static func line(_ r: RunCount, crew: Set<String>) -> AttributedString {
        r.parts(crew: crew).reduce(into: AttributedString()) { out, p in
            var a = AttributedString(p.text)
            if p.crew { a.foregroundColor = .blue }
            out += a
        }
    }
}

/// One of my runs and what's next for it. Went comes from a recorded run
/// (#71), so there's no Went or Didn't to tap; Not going takes back a plan.
struct MyRunRow: View {
    @EnvironmentObject var runs: Runs
    let run: MyRun
    let now: Date
    @Binding var sheet: RunCard.Sheet?

    var body: some View {
        let started = run.at.flatMap(RunClock.minutes).map { RunClock.minutes(now) >= $0 } ?? true
        VStack(alignment: .leading, spacing: 2) {
            switch (run.outcome, run.at) {
            case (.went?, _):
                if let score = run.score {
                    Text(String(format: "You went at %02d, %d/10", run.hour, score)).font(.footnote.weight(.semibold))
                    Button("Change rating") { sheet = .rate(run) }
                } else {
                    Text(String(format: "You went at %02d. How was it?", run.hour)).font(.footnote.weight(.semibold))
                    Button("Rate it") { sheet = .rate(run) }
                }
            case (.didntGo?, _):  // said on an older app
                Text(String(format: "You didn't go at %02d", run.hour)).font(.footnote)
            case (nil, let at?):
                Text("You're going at \(at)").font(.footnote.weight(.semibold))
                HStack {
                    if !started { Button("Change") { sheet = .going(run) } }
                    Button("Not going") { runs.record(.notGoing, run: run.run) }
                }
            default:
                EmptyView()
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

/// How was it, for one run: on the end-of-run screens and the run log (#71).
/// Rates `run`, or says nothing when there's no run to rate.
struct RateRun: View {
    @ObservedObject private var runs = Runs.shared
    let run: String?
    @State private var rating = false

    var body: some View {
        if let run {
            let score = runs.log.mine[run]?.score
            VStack(alignment: .leading, spacing: 4) {
                Text(score.map { "You rated it \($0)/10" } ?? "How was it?").font(.footnote.weight(.semibold))
                Button(score == nil ? "Rate it" : "Change rating") { rating = true }
            }
            .sheet(isPresented: $rating) {
                RateSheet(start: score ?? 7) { s in
                    runs.record(.rate, run: run, score: s)
                    rating = false
                }
            }
        }
    }
}

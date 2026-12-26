import Charts
import DwpFeed
import SwiftUI

// Equipment on the You tab (dwp #107): the site's foils and boards pages
// as cards (summary.json's gear, publish's numbers), a page per foil or
// board, and adding, renaming and retiring gear (queued edits, dwp #175;
// shown at once and kept on top of gear.csv until it has the change).
// Android: apps/android/phone/.../EquipmentScreens.kt.

/// Gear changes asked for from this phone, until gear.csv shows them.
@MainActor
final class GearEdits: ObservableObject {
    static let shared = GearEdits()
    private let key = "gear-edits"
    @Published private(set) var pending: [GearEdit]

    init() {
        pending = UserDefaults.standard.data(forKey: key)
            .flatMap { try? JSONDecoder().decode([GearEdit].self, from: $0) } ?? []
    }

    /// list with this phone's changes on top (not those that came to nothing).
    func shown(_ list: GearList) -> GearList {
        let log = EditQueue.shared.log
        return GearEdit.apply(pending.filter { !log.undone($0.id) }, to: list)
    }

    /// Queue it, from item as the phone shows it (nil: new gear); shown at once.
    func send(_ e: GearEdit, item: GearItem?) {
        var e = e
        let edit = Edit.gearItem(kind: e.kind, from: item, name: item == nil ? e.name : e.to,
                                 retired: e.retired, only: e.activities)
        e.id = edit.id
        EditQueue.shared.add([edit])
        pending = pending.filter { Date().timeIntervalSince($0.asked) < GearEdit.keep } + [e]
        if let data = try? JSONEncoder().encode(pending) { UserDefaults.standard.set(data, forKey: key) }
        let choices = RunChoiceStore.shared
        choices.setGear(GearEdit.apply([e], to: choices.gear))
        Pairing.shared.sendToWatch()
    }
}

/// The site's colours for every foil and board in the rider's summary.
private func gearColors(_ gear: [GearScope]) -> [String: Color] {
    GearColors.of(gear.flatMap { $0.foils.map(\.name) + $0.boards.map(\.name) }).mapValues { Color(hex: $0) }
}

extension Color {
    /// "#4269d0"
    init(hex: String) {
        let v = UInt64(hex.dropFirst(), radix: 16) ?? 0x9498a0
        self.init(red: Double((v >> 16) & 0xff) / 255, green: Double((v >> 8) & 0xff) / 255, blue: Double(v & 0xff) / 255)
    }
}

/// Foils | Boards, the activity's chips, then the cards.
struct EquipmentView: View {
    @ObservedObject private var store = RiderRuns.shared
    @ObservedObject private var choices = RunChoiceStore.shared
    @State private var kind: GearKind = .foil
    @State private var activity: String?
    @State private var editing = false
    @State private var opened: GearOpen?

    var body: some View { screenBody.screenName("equipment") }

    @ViewBuilder private var screenBody: some View {
        let scopes = store.summary.gear
        let scope = scopes.first { $0.activity == activity } ?? scopes.first
        let colors = gearColors(scopes)
        List {
            if let scope {
                // A tab per kind with gear, as activities.csv orders and names them (#187).
                let kinds = scope.kinds(choices.activities)
                let shownKind = kinds.contains(kind) ? kind : (kinds.first ?? .board)
                if kinds.count > 1 {
                    Picker("Gear", selection: $kind) {
                        ForEach(kinds, id: \.self) { Text($0.plural(choices.activities)).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .listRowBackground(Color.clear)
                }
                if scopes.count > 1 {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack {
                            ForEach(scopes) { s in
                                let on = s.activity == scope.activity
                                Button(Activity.find(s.activity, in: choices.activities).name) { activity = s.activity }
                                    .buttonStyle(.borderedProminent)
                                    .tint(on ? .accentColor : Color(.tertiarySystemFill))
                                    .foregroundStyle(on ? Color.white : Color.primary)
                                    .controlSize(.small)
                            }
                        }
                    }
                    .listRowBackground(Color.clear)
                }
                if let latest = scope.items(shownKind).max(by: { ($0.stats.last ?? 0) < ($1.stats.last ?? 0) }),
                   let last = latest.stats.last {
                    Text("Riding ").foregroundStyle(.secondary)
                        + Text(latest.name).bold().foregroundStyle(colors[latest.name] ?? .primary)
                        + Text(", out \(RunText.day(Date(timeIntervalSince1970: last)))").foregroundStyle(.secondary)
                }
                if shownKind == .board { BoardsOverview(scope: scope, colors: colors) }
                let foil = Activity.find(scope.activity, in: choices.activities).kinds.contains("foil")
                ForEach(GearCard.cards(kind: shownKind, foil: foil, downwind: scope.downwindOnly)) { card in
                    GearCardView(card: card, scope: scope, kind: shownKind, colors: colors) {
                        opened = GearOpen(name: $0, kind: shownKind, activity: scope.activity)
                    }
                }
            } else {
                Text("Your gear shows here once downwind.pro has published it.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Equipment")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { Button("Edit") { editing = true } }
        }
        .sheet(isPresented: $editing) { GearListEditor(kind: kind) }
        .navigationDestination(item: $opened) { GearItemView(name: $0.name, kind: $0.kind, activity: $0.activity) }
        .refreshable { await store.refresh() }
    }
}

/// The foil or board a card's row opens.
struct GearOpen: Hashable {
    let name: String
    let kind: GearKind
    let activity: String
}

/// One card: the total, then a row per foil or board, best first (five,
/// then "and N more"). The card is one List row, so its rows are borderless
/// buttons: several NavigationLinks in one row all fire on a tap, opening
/// the wrong page and stacking others behind it.
private struct GearCardView: View {
    let card: GearCard
    let scope: GearScope
    let kind: GearKind
    let colors: [String: Color]
    let open: (String) -> Void
    @State private var all = false

    var body: some View {
        let rows = card.rows(scope.items(kind))
        let top = rows.first?.value ?? 1
        VStack(alignment: .leading, spacing: 4) {
            Text(card.title).font(.caption).foregroundStyle(.secondary)
            if let v = card.value(scope.totals) {
                Text(GearCard.text(v, card.unit)).font(.title3.bold()).monospacedDigit()
            }
            ForEach(Array((all ? rows : Array(rows.prefix(5))).enumerated()), id: \.offset) { _, r in
                Button { open(r.item.name) } label: {
                    HStack(spacing: 6) {
                        Circle().fill(colors[r.item.name] ?? .gray).frame(width: 8, height: 8)
                        Text(r.item.name).font(.caption).lineLimit(1)
                        Spacer()
                        Text(GearCard.text(r.value, card.unit)).font(.caption.monospacedDigit())
                        GeometryReader { g in
                            let frac = card.lower ? (r.value > 0 ? (rows.first?.value ?? 0) / r.value : 0) : (top > 0 ? r.value / top : 0)
                            Capsule().fill(Color(.tertiarySystemFill))
                                .overlay(alignment: .leading) {
                                    Capsule().fill(colors[r.item.name] ?? .gray).frame(width: g.size.width * min(1, max(0, frac)))
                                }
                        }
                        .frame(width: 54, height: 4)
                        Image(systemName: "chevron.right").font(.caption2.bold()).foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.primary)
            }
            if rows.count > 5 {
                Button(all ? "Fewer" : "and \(rows.count - 5) more") { all.toggle() }
                    .font(.caption).buttonStyle(.plain).foregroundStyle(Color.accentColor)
            }
        }
        .padding(.vertical, 4)
    }
}

/// Boards: km over time, then each board's km by foil.
private struct BoardsOverview: View {
    let scope: GearScope
    let colors: [String: Color]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Mileage").font(.caption).foregroundStyle(.secondary)
            Chart {
                ForEach(scope.boards) { b in
                    ForEach(Array((scope.boardMiles[b.name] ?? []).enumerated()), id: \.offset) { _, p in
                        LineMark(x: .value("When", Date(timeIntervalSince1970: p.t)), y: .value("km", p.km),
                                 series: .value("Board", b.name))
                            .interpolationMethod(.stepEnd)
                            .foregroundStyle(colors[b.name] ?? .gray)
                    }
                }
            }
            .chartLegend(.hidden)
            .frame(height: 140)
        }
        ForEach(scope.boards) { b in
            NavigationLink {
                GearItemView(name: b.name, kind: .board, activity: scope.activity)
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Circle().fill(colors[b.name] ?? .gray).frame(width: 8, height: 8)
                        Text(b.name).font(.subheadline.bold()).lineLimit(1)
                        Spacer()
                        Text(GearCard.text(b.stats.dist, .km)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    KmByFoilBar(parts: scope.foils(onBoard: b.name), colors: colors)
                }
            }
        }
    }
}

/// A board's km split by foil, one bar.
private struct KmByFoilBar: View {
    let parts: [(foil: String, km: Double)]
    let colors: [String: Color]

    var body: some View {
        let total = max(parts.reduce(0) { $0 + $1.km }, 0.001)
        VStack(alignment: .leading, spacing: 2) {
            GeometryReader { g in
                HStack(spacing: 0) {
                    ForEach(Array(parts.enumerated()), id: \.offset) { _, p in
                        Rectangle().fill(colors[p.foil] ?? Color(.systemGray3)).frame(width: g.size.width * p.km / total)
                    }
                }
            }
            .frame(height: 8)
            .clipShape(RoundedRectangle(cornerRadius: 3))
            Text(parts.prefix(3).map { "\($0.foil) \(GearCard.text($0.km, .km))" }.joined(separator: " · "))
                .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
        }
    }
}

/// One foil or board: its numbers (a best opens its run), sessions by
/// month, what it went with, and its runs. What it went with doubles as a
/// filter: untick a foil on a board's page (a board on a foil's) and the
/// numbers, months and runs leave its runs out, worked out on the phone
/// (GearStats.of). Remembered per page.
struct GearItemView: View {
    @ObservedObject private var store = RiderRuns.shared
    @ObservedObject private var choices = RunChoiceStore.shared
    let name: String
    let kind: GearKind
    let activity: String
    @State private var openRun: String?
    /// The unticked names, one a line.
    @AppStorage private var unticked: String

    init(name: String, kind: GearKind, activity: String) {
        self.name = name
        self.kind = kind
        self.activity = activity
        _unticked = AppStorage(wrappedValue: "", "gear-filter|\(kind.rawValue)|\(activity)|\(name)")
    }

    /// What its page filters by: a foil's boards, anything else's foils.
    private var other: GearKind { kind == .foil ? .board : .foil }

    var body: some View {
        let scope = store.summary.gear.first { $0.activity == activity }
        let item = scope?.items(kind).first { $0.name == name }
        List {
            if let scope, let item {
                let pairs = kind == .foil ? scope.boards(underFoil: name).map { ($0.board, $0.km) }
                    : kind == .board ? scope.foils(onBoard: name).map { ($0.foil, $0.km) }
                    : foilsWith(scope)
                // Names no longer on the page don't filter.
                let off = Set(unticked.split(separator: "\n").map(String.init)).intersection(pairs.map(\.0))
                // The scope's runs, as its numbers (web scope.js scopeRuns).
                let all = store.runs.filter {
                    GearOf.uses($0, kind, name) && $0.activity == activity && (!scope.downwindOnly || $0.downwind)
                }
                    .sorted { $0.start > $1.start }
                let runs = off.isEmpty ? all : all.filter { r in !off.contains { GearOf.uses(r, other, $0) } }
                let s = off.isEmpty ? item.stats : GearStats.of(runs)
                Section {
                    if let first = s.first, let last = s.last {
                        let count = off.isEmpty ? "\(s.sessions) sessions" : "\(s.sessions) of \(item.stats.sessions) sessions"
                        Text("First \(RunText.day(Date(timeIntervalSince1970: first))) · last \(RunText.day(Date(timeIntervalSince1970: last))) · \(count)")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    let foil = Activity.find(activity, in: choices.activities).kinds.contains("foil")
                    let cards = GearCard.cards(kind: kind, foil: foil, downwind: scope.downwindOnly)
                        .filter { $0.title != "Sessions" && $0.value(s) != nil }
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 3), spacing: 6) {
                        ForEach(cards) { c in
                            // One List row: borderless buttons, not NavigationLinks (see GearCardView).
                            if let id = c.run(s) {
                                Button { openRun = id } label: { cell(c, s) }.buttonStyle(.borderless).foregroundStyle(.primary)
                            } else {
                                cell(c, s)
                            }
                        }
                    }
                }
                Section("Sessions by month") { MonthBars(months: off.isEmpty ? item.months : GearStats.months(runs)) }
                if pairs.count > 1 {
                    Section {
                        ForEach(Array(pairs.enumerated()), id: \.offset) { _, p in
                            let on = !off.contains(p.0)
                            Button { toggle(p.0, off: off, names: pairs.map(\.0)) } label: {
                                HStack {
                                    Image(systemName: on ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(on ? Color.accentColor : Color.secondary)
                                    Text(p.0).foregroundStyle(on ? .primary : .secondary)
                                    Spacer()
                                    Text(GearCard.text(p.1, .km)).foregroundStyle(.secondary).monospacedDigit()
                                }
                            }
                        }
                    } header: {
                        HStack {
                            Text(kind == .foil ? "On these boards" : kind == .board ? "Foils on it" : "Foils with it")
                            Spacer()
                            if !off.isEmpty {
                                Button("Show all") { unticked = "" }.font(.caption).textCase(nil)
                            }
                        }
                    } footer: {
                        Text(off.isEmpty ? "Untick one to leave its runs out." : "\(pairs.count - off.count) of \(pairs.count)")
                    }
                } else if let p = pairs.first {
                    Section(kind == .foil ? "On these boards" : kind == .board ? "Foils on it" : "Foils with it") {
                        HStack {
                            Text(p.0)
                            Spacer()
                            Text(GearCard.text(p.1, .km)).foregroundStyle(.secondary).monospacedDigit()
                        }
                    }
                }
                Section(off.isEmpty ? "Runs" : "Runs · \(runs.count)") {
                    ForEach(runs.prefix(50), id: \.id) { r in
                        NavigationLink { RunPageView(id: r.id) } label: { RunRow(run: r, best: store.bests.contains(r.id)) }
                    }
                }
            } else {
                Text("No runs on \(name) yet.").foregroundStyle(.secondary)
            }
        }
        .navigationTitle(name)
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $openRun) { RunPageView(id: $0) }
    }

    /// The foils a tail, wing, ... went with, by km, most first, from the
    /// scope's runs (summary.json pairs only boards with foils).
    private func foilsWith(_ scope: GearScope) -> [(String, Double)] {
        let runs = store.runs.filter {
            GearOf.uses($0, kind, name) && $0.activity == activity && (!scope.downwindOnly || $0.downwind)
        }
        return Dictionary(grouping: runs) { GearOf.foil($0) ?? "unknown foil" }
            .map { ($0.key, $0.value.reduce(0) { $0 + $1.distanceKm }) }
            .sorted { $0.1 > $1.1 }
    }

    /// Ticks or unticks one; at least one stays ticked.
    private func toggle(_ n: String, off: Set<String>, names: [String]) {
        var o = off
        if o.contains(n) { o.remove(n) } else if o.count + 1 < names.count { o.insert(n) }
        unticked = names.filter(o.contains).joined(separator: "\n")
    }

    private func cell(_ c: GearCard, _ s: GearStats) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(c.title).font(.caption2).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.7)
            Text(c.value(s).map { GearCard.text($0, c.unit) } ?? "—").font(.headline).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(.secondarySystemBackground)))
    }
}

/// Runs a month for the last twelve months.
private struct MonthBars: View {
    let months: [String: Int]
    static let letters = ["J", "F", "M", "A", "M", "J", "J", "A", "S", "O", "N", "D"]

    var body: some View {
        let cal = FeedTime.hawaiiCalendar
        let now = Date()
        let keys: [(String, String)] = (0..<12).reversed().compactMap { back in
            guard let d = cal.date(byAdding: .month, value: -back, to: now) else { return nil }
            let c = cal.dateComponents([.year, .month], from: d)
            let key = String(format: "%04d-%02d", c.year ?? 0, c.month ?? 0)
            return (key, Self.letters[max(0, min(11, (c.month ?? 1) - 1))])
        }
        Chart {
            ForEach(Array(keys.enumerated()), id: \.offset) { i, k in
                BarMark(x: .value("Month", "\(i)"), y: .value("Runs", months[k.0] ?? 0))
            }
        }
        .chartXAxis {
            AxisMarks(values: keys.indices.map { "\($0)" }) { v in
                AxisValueLabel { Text(keys[Int(v.as(String.self) ?? "0") ?? 0].1) }
            }
        }
        .frame(height: 110)
    }
}

/// Your gear: riding first, retired below, + Add. Tap one to change it.
struct GearListEditor: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var choices = RunChoiceStore.shared
    @ObservedObject private var edits = GearEdits.shared
    @State var kind: GearKind
    @State private var form: GearItem?
    @State private var adding = false

    var body: some View {
        let gear = edits.shown(choices.gear).items
        let mine = gear.filter { $0.kind == kind.rawValue }
        // Every kind an activity takes, or the rider has (#187).
        let kinds = GearKind.all(choices.activities, also: gear.map(\.kind))
        NavigationStack {
            List {
                if kinds.count > 4 {
                    Picker("Gear", selection: $kind) {
                        ForEach(kinds, id: \.self) { Text($0.plural(choices.activities)).tag($0) }
                    }
                    .pickerStyle(.menu)
                    .listRowBackground(Color.clear)
                } else {
                    Picker("Gear", selection: $kind) {
                        ForEach(kinds, id: \.self) { Text($0.plural(choices.activities)).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .listRowBackground(Color.clear)
                }
                Section("Riding") {
                    ForEach(mine.filter { !$0.retired }, id: \.name) { row($0) }
                    Button("Add a \(kind.rawValue)") { adding = true }
                }
                let retired = mine.filter(\.retired)
                if !retired.isEmpty {
                    Section("Retired · \(retired.count)") {
                        ForEach(retired, id: \.name) { row($0).foregroundStyle(.secondary) }
                    }
                }
            }
            .navigationTitle("Your gear")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .sheet(item: Binding(get: { form.map(FormItem.init) }, set: { form = $0?.item })) { f in
                GearForm(kind: kind, item: f.item)
            }
            .sheet(isPresented: $adding) { GearForm(kind: kind, item: nil) }
        }
    }

    private struct FormItem: Identifiable {
        let item: GearItem
        var id: String { item.kind + "|" + item.name }
    }

    private func row(_ g: GearItem) -> some View {
        Button { form = g } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(g.name).foregroundStyle(.primary)
                Text(([g.runs == 1 ? "1 run" : "\(g.runs) runs"]
                      + [g.last.map { "last " + RunText.day(Date(timeIntervalSince1970: $0)) }].compactMap { $0 })
                        .joined(separator: " · "))
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
    }
}

/// Add one, or change one: its name, what it's for, retired.
struct GearForm: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var choices = RunChoiceStore.shared
    let kind: GearKind
    /// nil: a new one.
    let item: GearItem?
    @State private var name = ""
    @State private var only: Set<String> = []
    @State private var retired = false
    @State private var sending = false
    @State private var problem: String?

    var body: some View {
        let acts = choices.activities.filter { $0.kinds.contains(kind.rawValue) }
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        NavigationStack {
            Form {
                Section("Name") { TextField(Self.example[kind.rawValue].map { "e.g. \($0)" } ?? "Full name", text: $name) }
                Section {
                    ForEach(acts) { a in
                        Toggle(a.name, isOn: Binding(get: { only.isEmpty || only.contains(a.slug) }, set: { on in
                            var s = only.isEmpty ? Set(acts.map(\.slug)) : only
                            if on { s.insert(a.slug) } else { s.remove(a.slug) }
                            only = s.count == acts.count ? [] : s
                        }))
                    }
                } header: { Text("Used for") } footer: { Text("The pickers offer it only for these.") }
                if item != nil {
                    Section {
                        Toggle("Retired", isOn: $retired)
                    } footer: { Text("Retired gear leaves the pickers; its runs and stats stay.") }
                }
                Section {
                    Text(problem ?? (item == nil ? "Takes a minute or two to show on downwind.pro."
                                     : "A new name changes every run that used it. Takes a minute or two to show."))
                        .font(.footnote).foregroundStyle(problem == nil ? Color.secondary : Color.red)
                }
            }
            .navigationTitle(item == nil ? "New \(kind.rawValue.replacingOccurrences(of: "_", with: " "))"
                             : kind.rawValue.replacingOccurrences(of: "_", with: " ").capitalized)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if sending { ProgressView() } else {
                        Button("Save") { save(trimmed) }
                            .disabled(trimmed.isEmpty || trimmed.count > 80 || GearName.isUnspecified(trimmed))
                    }
                }
            }
        }
        .onAppear {
            name = item?.name ?? ""
            only = Set(item?.only ?? [])
            retired = item?.retired ?? false
        }
    }

    private static let example = ["foil": "Axis Spitfire 1180", "board": "Kalama Gator 95", "tail": "F4 125XS",
                                  "wing": "Duotone Unit 5.5"]

    private func save(_ newName: String) {
        let e: GearEdit
        if let item {
            e = GearEdit(kind: kind.rawValue, name: item.name, to: newName == item.name ? nil : newName,
                         retired: retired == item.retired ? nil : retired,
                         activities: Set(item.only) == only ? nil : only.sorted())
            guard e.to != nil || e.retired != nil || e.activities != nil else { dismiss(); return }
        } else {
            e = GearEdit(kind: kind.rawValue, name: newName, activities: only.isEmpty ? nil : only.sorted())
        }
        GearEdits.shared.send(e, item: item)
        dismiss()
    }
}

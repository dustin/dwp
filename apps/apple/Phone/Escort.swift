import CoreLocation
import DwpFeed
import SwiftUI
import UIKit

/// Escort mode (dwp #68): someone watching from a boat, a jet ski or the
/// shore shares where they are, so riders and followers can see them on
/// the live map, the radar and Who's out. Started from the live map; it
/// records nothing and uploads nothing. Every 10 s the points since the
/// last batch that got through go to POST /app/live with `escort` {label
/// (its name), for}, signed like a run's; ones that don't get through go with
/// the next. Location as the phone's run recorder gets it
/// (CLLocationUpdate.liveUpdates under a CLBackgroundActivitySession), so
/// it carries on with the screen locked. Stops by itself after `maxTime`.
/// Not while the phone records a run of its own.
///
/// Messages (#164, #171): one tap sends a saved message (EscortMessage) to
/// one rider or all it's with, with the next batch, right away; one with a
/// place is placed with a tap on the map first. The escort writes its own
/// (text, emoji, color, acknowledgement) and keeps them on this phone.
/// Riders in this escort's crews see them; whose watch or phone picked each
/// up, and who acknowledged it, comes back in the live feed (EscortHint.got,
/// .seen). The same message again within EscortHint.repeatWindow isn't sent:
/// the one already sent flashes with how it's doing.
@MainActor
final class EscortSender: ObservableObject {
    static let shared = EscortSender()
    static let every: Duration = .seconds(10)
    /// A point at most this often (s).
    static let spacing = 5.0
    static let maxTime: TimeInterval = 4 * 3600

    /// What it's sharing as, while on.
    @Published private(set) var info: EscortInfo?
    @Published private(set) var since: Date?
    @Published private(set) var sentAt: Date?
    /// Why the last try didn't get through (it keeps trying).
    @Published private(set) var failing: String?
    /// The server refused it: stopped.
    @Published private(set) var refused: String?
    @Published private(set) var problem: String?
    /// A message with a place, waiting for a tap on the map to place it.
    @Published var placing: EscortMessage?
    /// Who the next message is for: nil, all it's with.
    @Published var hintTo: String?
    /// The messages sent this time out, newest first.
    @Published private(set) var sent: [EscortHint] = []
    /// What crew-mates sent this escort in the last 10 min (a rider's "Pick
    /// me up"), newest first: the reply's `crew`, as a rider's watch gets it.
    @Published private(set) var heard: [CrewHeard] = []
    /// When each got through.
    @Published private(set) var through: [String: Date] = [:]
    /// A message tapped again too soon: the one already sent, to flash.
    @Published private(set) var echo: String?

    var on: Bool { info != nil }

    /// This escort's live session (its row in the live feed has who acknowledged what).
    private(set) var session = ""
    private var pending: [LivePoint] = []
    private var pendingHints: [EscortHint] = []
    private var lastT = 0.0
    private var background: CLBackgroundActivitySession?
    private var updates: Task<Void, Never>?
    private var loop: Task<Void, Never>?
    private var sending = false
    /// After a 400 (dwp-api couldn't read a batch), the next try waits till
    /// then: sharing stays on, just not every tick (dwp #227).
    private var holdUntil: Date?

    func start(_ info: EscortInfo) {
        stopLocal()
        self.info = info
        session = UUID().uuidString
        since = Date()
        sentAt = nil
        failing = nil
        refused = nil
        problem = nil
        pending = []
        pendingHints = []
        placing = nil
        hintTo = nil
        sent = []
        through = [:]
        lastT = 0
        let manager = CLLocationManager()
        if manager.authorizationStatus == .notDetermined { manager.requestWhenInUseAuthorization() }
        if manager.authorizationStatus == .denied || manager.authorizationStatus == .restricted {
            problem = "Location is off for Downwind Pro: Settings → Privacy → Location Services."
        }
        background = CLBackgroundActivitySession()
        updates = Task { [weak self] in
            do {
                for try await u in CLLocationUpdate.liveUpdates(.otherNavigation) {
                    guard let self, !Task.isCancelled else { return }
                    if let l = u.location { self.take(l) }
                }
            } catch {
                self?.problem = "GPS stopped: \(error.localizedDescription)"
            }
        }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                if let s = self.since, Date().timeIntervalSince(s) > Self.maxTime {
                    await self.stop()
                    return
                }
                await self.send(ended: false)
                try? await Task.sleep(for: Self.every)
            }
        }
    }

    /// Changed who they're with or the label, mid-way: goes with the next batch.
    func update(_ info: EscortInfo) {
        guard on else { return }
        self.info = info
    }

    /// Send a message now; one with a place waits for a tap on the map.
    func send(_ m: EscortMessage, at place: (lat: Double, lon: Double)? = nil) {
        guard on else { return }
        if m.place && place == nil {
            placing = placing?.id == m.id ? nil : m
            return
        }
        placing = nil
        let h = m.hint(t: Date().timeIntervalSince1970.rounded(), to: hintTo.map { [$0] } ?? [], at: place)
        // Tapped again before it showed as sent: it's on its way, don't send it twice.
        if let prior = sent.first(where: { h.repeats($0) }) {
            echo = prior.id
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(2))
                if self?.echo == prior.id { self?.echo = nil }
            }
            return
        }
        pendingHints.append(h)
        sent.insert(h, at: 0)
        if sent.count > 30 { sent.removeLast(sent.count - 30) }
        EscortMessages.shared.used(m.id)
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        Task { await send(ended: false) }
    }

    /// The last time this message went to whoever it'd go to now, within
    /// `recent` seconds: its chip shows how it's doing.
    func recent(_ m: EscortMessage, within recent: Double = 120) -> EscortHint? {
        let now = Date().timeIntervalSince1970
        let probe = m.hint(t: now, to: hintTo.map { [$0] } ?? [])
        return sent.first { now - $0.t < recent && $0.title == probe.title && $0.symbol == probe.symbol
            && $0.kind == probe.kind && Set(($0.to ?? []).map { $0.lowercased() }) == Set((probe.to ?? []).map { $0.lowercased() }) }
    }

    /// How a sent message is doing with each rider: from this escort's row
    /// in the live feed (who picked it up, who acknowledged it).
    func receipts(_ h: EscortHint, mine: LiveFeed.Escort?) -> [HintReceipt] {
        var listed = h
        if let l = mine?.hints?.first(where: { $0.id == h.id }) {
            listed.got = l.got
            listed.seen = l.seen
        }
        return listed.receipts(targets: targets(h), through: through[h.id] != nil)
    }

    /// Who a message went to: those named, else everyone it's with.
    func targets(_ h: EscortHint) -> [String] {
        if let to = h.to, !to.isEmpty { return to }
        return info?.riders ?? []
    }

    /// Stop sharing: the last batch says so, and the escort leaves the map.
    func stop() async {
        guard on else { return }
        updates?.cancel()
        loop?.cancel()
        background?.invalidate()
        background = nil
        await send(ended: true)
        stopLocal()
    }

    private func stopLocal() {
        updates?.cancel()
        loop?.cancel()
        background?.invalidate()
        background = nil
        updates = nil
        loop = nil
        info = nil
        since = nil
    }

    private func take(_ l: CLLocation) {
        guard l.horizontalAccuracy >= 0, l.horizontalAccuracy < 100 else { return }
        let t = l.timestamp.timeIntervalSince1970.rounded()
        guard t - lastT >= Self.spacing else { return }
        lastT = t
        pending.append(LivePoint.escort(t: Int(t), lat: l.coordinate.latitude, lon: l.coordinate.longitude,
                                 spd: l.speed >= 0 ? l.speed : nil))
        if pending.count > Live.maxPoints { pending.removeFirst(pending.count - Live.maxPoints) }
    }

    private func send(ended: Bool) async {
        guard !sending, let info, let start = since, refused == nil else { return }
        if !ended, let h = holdUntil, Date() < h { return }
        let points = pending
        let hints = pendingHints
        if points.isEmpty && hints.isEmpty && !ended { return }
        guard let id = Identity.load() else { return }
        let body = EscortBody(key: id.publicKey, session: session, started: start.timeIntervalSince1970,
                              points: points, ended: ended, escort: info, hints: hints)
        guard let data = try? JSONEncoder().encode(body), let sig = try? id.key.signature(for: data) else { return }
        sending = true
        defer { sending = false }
        var req = URLRequest(url: LiveSender.api)
        req.httpMethod = "POST"
        req.httpBody = data
        req.timeoutInterval = LiveSender.timeout
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(sig.base64EncodedString(), forHTTPHeaderField: "X-Signature")
        req.setValue(DeviceAbout.agent, forHTTPHeaderField: "User-Agent")
        guard let (reply, resp) = try? await URLSession.shared.data(for: req),
              let status = (resp as? HTTPURLResponse)?.statusCode else {
            failing = "no connection"
            return
        }
        switch status {
        case 200:
            failing = nil
            sentAt = Date()
            let sent = Set(points.map(\.t))
            pending.removeAll { sent.contains($0.t) }
            let ids = Set(hints.map(\.id))
            pendingHints.removeAll { ids.contains($0.id) }
            for id in ids { through[id] = Date() }
            struct Reply: Decodable { var crew: [LiveFeed.Escort]? }
            let crew = (try? JSONDecoder().decode(Reply.self, from: reply))?.crew ?? []
            heard = crew.flatMap { e in (e.hints ?? []).filter(\.showable).map { CrewHeard(from: e.title, hint: $0) } }
                .sorted { $0.hint.t > $1.hint.t }
        case 401, 403:  // not linked, banned, the session ended: stop sharing
            struct Problem: Decodable { var error: String }
            refused = (try? JSONDecoder().decode(Problem.self, from: reply))?.error ?? "refused (\(status))"
            stopLocal()
        case 400:
            // dwp-api couldn't read the batch (an app and server that
            // disagree): no reason to leave the map; try again in a while
            struct Problem: Decodable { var error: String }
            failing = "HTTP 400: " + ((try? JSONDecoder().decode(Problem.self, from: reply))?.error ?? "refused")
            holdUntil = Date().addingTimeInterval(LiveSender.holdAfterRefusal)
        default:
            failing = "HTTP \(status)"
        }
    }
}

/// Starting escort mode, or changing it: its name and icon, and which of
/// the riders out now they're with (none is fine).
struct EscortSetupView: View {
    @ObservedObject private var escort = EscortSender.shared
    @ObservedObject private var out = WhosOut.shared
    @Environment(\.dismiss) private var dismiss
    @AppStorage("escortLabel") private var label = ""
    @AppStorage("escortIcon") private var icon = EscortIcon.icon
    @State private var with = Set<String>()
    @FocusState private var naming: Bool

    var body: some View {
        let riders = out.trails.shown.filter { !$0.finished && !$0.isReplay }.map(\.rider)
        Form {
            // The name in a section of its own, apart from the icon grid's
            // taps (Dustin 2026-12-24: couldn't type a name).
            Section("Name") {
                TextField("Name, e.g. Walter's boat", text: $label)
                    .textInputAutocapitalization(.words)
                    .submitLabel(.done)
                    .focused($naming)
                    .contentShape(Rectangle())
                    .onTapGesture { naming = true }
            }
            Section {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 6), spacing: 8) {
                    ForEach(EscortIcon.choices, id: \.self) { i in
                        Button { icon = i } label: {
                            Text(i).font(.title2).frame(width: 40, height: 40)
                                .background(Circle().fill(i == icon ? Color.accentColor.opacity(0.35) : .clear))
                        }
                        .buttonStyle(.borderless)
                        .accessibilityAddTraits(i == icon ? .isSelected : [])
                    }
                }
                .padding(.vertical, 4)
            } header: {
                Text("Icon")
            } footer: {
                Text("Riders and followers see where you are on the live map and the radar until you stop, or for 4 hours.")
            }
            Section("Who you're with") {
                if riders.isEmpty {
                    Text("Nobody's out right now. You can still share.").foregroundStyle(.secondary)
                }
                ForEach(riders, id: \.self) { r in
                    Button {
                        if with.contains(r) { with.remove(r) } else { with.insert(r) }
                    } label: {
                        HStack {
                            Text(r).foregroundStyle(.primary)
                            Spacer()
                            if with.contains(r) { Image(systemName: "checkmark").foregroundStyle(.tint) }
                        }
                    }
                }
            }
            if escort.on {
                Section {
                    Button("Stop sharing", role: .destructive) {
                        Task { await escort.stop() }
                        dismiss()
                    }
                }
            }
        }
        .navigationTitle(escort.on ? "Escorting" : "Be an escort")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button(escort.on ? "Save" : "Start") {
                    let info = EscortInfo(label: label, icon: icon, riders: with.sorted())
                    if escort.on { escort.update(info) } else { escort.start(info) }
                    dismiss()
                }
            }
        }
        .onAppear {
            with = Set(escort.info?.riders ?? [])
            // a new escort starts as the rider's real name, else their username as it is
            if label.trimmingCharacters(in: .whitespaces).isEmpty, let d = EscortInfo.defaultLabel(
                me: WhosOut.me, ridersCSV: SiteFiles().cached(SiteFiles.Path.riders).map { String(decoding: $0.data, as: UTF8.self) }) {
                label = d
            }
        }
    }
}

/// The escort's saved messages (#171), kept on this phone, with how often
/// each is sent (the most used come first on the docked bar).
@MainActor
final class EscortMessages: ObservableObject {
    static let shared = EscortMessages()
    private let d = UserDefaults.standard

    @Published var list: [EscortMessage] {
        didSet { if let data = try? JSONEncoder().encode(list) { d.set(data, forKey: "escort-messages") } }
    }
    @Published private(set) var uses: [String: Int]

    init() {
        list = d.data(forKey: "escort-messages").flatMap { try? JSONDecoder().decode([EscortMessage].self, from: $0) }
            ?? EscortMessage.starting
        uses = d.dictionary(forKey: "escort-message-uses") as? [String: Int] ?? [:]
    }

    func used(_ id: String) {
        uses[id, default: 0] += 1
        d.set(uses, forKey: "escort-message-uses")
    }

    func save(_ m: EscortMessage) {
        if let i = list.firstIndex(where: { $0.id == m.id }) { list[i] = m } else { list.append(m) }
    }

    /// The docked bar's: the most sent, then the list's order.
    func top(_ n: Int) -> [EscortMessage] {
        let order = Dictionary(uniqueKeysWithValues: list.enumerated().map { ($1.id, $0) })
        return Array(list.sorted { (uses[$0.id] ?? 0, -(order[$0.id] ?? 0)) > (uses[$1.id] ?? 0, -(order[$1.id] ?? 0)) }.prefix(n))
    }
}

/// How a sent message is doing, rider by rider (#171 receipts): "✓✓ Dustin
/// acknowledged 4 s · ✓ Walter not picked up yet". ✓ on the server, ✓✓ on
/// the rider's watch or phone, green once acknowledged.
struct ReceiptLine: View {
    let hint: EscortHint
    let receipts: [HintReceipt]
    let through: Bool

    var body: some View {
        if receipts.isEmpty {
            Text(through ? "✓ Sent · not picked up yet" : "Sending…")
                .font(.caption2).foregroundStyle(through ? Color.secondary : Color.orange)
        } else {
            let parts = receipts.map { r -> Text in
                let name = r.rider
                let age = r.after.map { " " + OutText.age($0) } ?? ""
                switch r.state {
                case .sending: return Text("… \(name) sending").foregroundColor(.orange)
                case .sent: return Text("✓ \(name) not picked up yet").foregroundColor(.yellow)
                case .got:
                    return hint.needsAck ? Text("✓✓ \(name) has it, not acknowledged").foregroundColor(.yellow)
                        : Text("✓✓ \(name) has it\(age)").foregroundColor(.green)
                case .acknowledged: return Text("✓✓ \(name) acknowledged\(age)").foregroundColor(.green)
                }
            }
            parts.dropFirst().reduce(parts.first ?? Text("")) { $0 + Text(" · ") + $1 }
                .font(.caption2)
        }
    }
}

/// A message's state in one mark, for its chip: … sending, ✓ sent, ✓✓ every
/// rider has it (acknowledged, when it asks for that).
enum ReceiptBadge {
    static func of(_ h: EscortHint, _ rs: [HintReceipt], through: Bool) -> (String, Color) {
        guard through else { return ("…", .orange) }
        if rs.isEmpty { return ("✓", .white) }
        let done: HintReceipt.State = h.needsAck ? .acknowledged : .got
        if rs.allSatisfy({ $0.state == done || $0.state == .acknowledged }) { return ("✓✓", .green) }
        if rs.contains(where: { $0.state == .got || $0.state == .acknowledged }) { return ("✓✓", .white) }
        return ("✓", .white)
    }
}

/// A message a crew-mate sent the escort, and who.
struct CrewHeard: Identifiable, Equatable {
    let from: String
    let hint: EscortHint
    var id: String { hint.id }
}

/// The live map's line about escort mode: a button to start it, or what
/// it's sharing and a Stop. Its messages are a sheet (MessagesView, the
/// panel's Messages button) and how the last one did is SendBanner.
struct EscortBar: View {
    @ObservedObject private var escort = EscortSender.shared
    @ObservedObject private var recorder = Recorder.shared
    @State private var setup = false

    var body: some View {
        Group {
            if let info = escort.info {
                HStack(spacing: 8) {
                    Text(info.icon)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Sharing as \(info.label ?? "an escort")")
                            .font(.subheadline.bold()).lineLimit(1)
                        Text(status).font(.caption).foregroundStyle(escort.failing != nil ? .orange : .secondary)
                            .lineLimit(1)
                    }
                    Spacer()
                    Button("Edit") { setup = true }.font(.caption)
                    Button("Stop", role: .destructive) { Task { await escort.stop() } }
                        .buttonStyle(.borderedProminent).tint(.red).font(.caption.bold())
                }
                if let m = escort.placing {
                    Text("Tap the map to place \(m.text.lowercased())").font(.caption).foregroundStyle(.yellow)
                }
                // what riders in your crews sent you, newest first
                ForEach(escort.heard.prefix(2)) { h in
                    MessageChip(emoji: h.hint.symbol, text: h.hint.title, tint: h.hint.tint, note: h.from, font: .subheadline.bold())
                }
            } else if recorder.phase != .running && recorder.phase != .saving {
                Button { setup = true } label: {
                    Label("Be an escort", systemImage: "ferry")
                        .font(.caption)
                }
                if let why = escort.refused {
                    Text("Escort stopped: \(why)").font(.caption2).foregroundStyle(.orange)
                }
            }
        }
        .sheet(isPresented: $setup) { NavigationStack { EscortSetupView() } }
    }

    private var status: String {
        if let p = escort.problem { return p }
        if let f = escort.failing { return "Not getting through (\(f)), retrying" }
        let with = escort.info.flatMap { $0.riders.isEmpty ? nil : "with " + $0.riders.joined(separator: ", ") }
        let sent = escort.sentAt.map { "sent \(OutText.age(Date().timeIntervalSince($0))) ago" } ?? "starting…"
        return [with, sent].compactMap { $0 }.joined(separator: " · ")
    }
}

/// How the escort's last message is doing, over the map (Dustin
/// 2026-12-24: very obvious that it's being sent, delivered, acknowledged,
/// and on screen for at least a few seconds): sending, ✓ sent, ✓✓ each
/// rider has it, acknowledged. It stays until every rider has it (or
/// acknowledged it, when it asks for that) and `linger` seconds more, or
/// `giveUp` seconds at most; a tap opens the messages.
struct SendBanner: View {
    var mine: LiveFeed.Escort?
    let now: Double
    var open: () -> Void = {}
    @ObservedObject private var escort = EscortSender.shared
    static let linger = 8.0

    var body: some View {
        if let h = escort.sent.first {
            let rs = escort.receipts(h, mine: mine)
            let through = escort.through[h.id] != nil
            if Self.showing(h, rs, through: through, now: now) || escort.echo == h.id {
                let badge = ReceiptBadge.of(h, rs, through: through)
                Button(action: open) {
                    HStack(alignment: .top, spacing: 8) {
                        Text(h.symbol).font(.title3)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(h.title) → \(h.to.map { $0.joined(separator: ", ") } ?? "everyone")")
                                .font(.subheadline.bold()).foregroundStyle(.primary).lineLimit(1)
                            ReceiptLine(hint: h, receipts: rs, through: through)
                        }
                        Spacer(minLength: 0)
                        Text(badge.0).font(.headline.weight(.heavy)).foregroundStyle(badge.1)
                    }
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 12).fill(.ultraThinMaterial))
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(escort.echo == h.id ? Color.yellow : h.tint.color, lineWidth: 2))
                }
                .buttonStyle(.plain)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
    }

    /// Showing at `now`: until it's done with every rider plus `linger`,
    /// at most a minute (two for one asking for an acknowledgement).
    static func showing(_ h: EscortHint, _ rs: [HintReceipt], through: Bool, now: Double) -> Bool {
        let giveUp = h.needsAck ? 120.0 : 60.0
        let target: HintReceipt.State = h.needsAck ? .acknowledged : .got
        let done = through && !rs.isEmpty && rs.allSatisfy { $0.state == target || $0.state == .acknowledged }
        if done, let last = rs.compactMap(\.after).max() { return now < h.t + last + linger }
        return now - h.t < giveUp
    }
}

/// The riders an escort is with: how far and which way from it, and how
/// fast; off course in orange (#170).
struct RiderStrip: View {
    let with: [LiveTrails.Trail]
    let here: OutRider.Pt?
    let now: Double

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(with) { t in
                    VStack(alignment: .leading, spacing: 1) {
                        Text(t.rider).font(.caption.bold())
                        Text(line(t)).font(.caption2).foregroundStyle(t.offCourse ? .orange : .secondary).lineLimit(1)
                    }
                    .padding(.horizontal, 8).padding(.vertical, 5)
                    .background(RoundedRectangle(cornerRadius: 9).fill(Color.black.opacity(0.35)))
                    .overlay(RoundedRectangle(cornerRadius: 9).stroke(Color.orange, lineWidth: t.offCourse ? 2 : 0))
                }
            }
        }
    }

    private func line(_ t: LiveTrails.Trail) -> String {
        if t.offCourse, let w = t.route?.offWords { return w.components(separatedBy: " · ").first ?? w }
        guard let s = t.stats(now: now) else { return "—" }
        var parts: [String] = []
        if let h = here {
            let (v, u) = Geo.distance(Geo.meters(h.lat, h.lon, s.last.lat, s.last.lon))
            parts.append("\(v) \(u) \(Geo.compass(Geo.bearing(h.lat, h.lon, s.last.lat, s.last.lon)))")
        }
        if let v = s.speed { parts.append("\(Units.current.speedWhole(v * 3.6))") }
        return parts.joined(separator: " · ")
    }
}

/// Who the next message is for.
struct ToMenu: View {
    let riders: [String]
    @ObservedObject private var escort = EscortSender.shared

    var body: some View {
        Menu {
            Button(riders.count > 1 ? "Everyone (\(riders.count))" : "Everyone") { escort.hintTo = nil }
            ForEach(riders, id: \.self) { r in Button(r) { escort.hintTo = r } }
        } label: {
            Label("To \(escort.hintTo ?? (riders.count > 1 ? "everyone (\(riders.count))" : "everyone"))",
                  systemImage: "chevron.down")
                .font(.caption.bold())
        }
    }
}

/// One saved message: a tap sends it (or, with a place, waits for the map).
struct SendChip: View {
    let m: EscortMessage
    var mine: LiveFeed.Escort? = nil
    var after: () -> Void = {}
    @ObservedObject private var escort = EscortSender.shared

    var body: some View {
        let last = escort.recent(m)
        Button {
            escort.send(m)
            after()
        } label: {
            HStack(spacing: 4) {
                Text(m.emoji)
                Text(m.text).lineLimit(1).minimumScaleFactor(0.7)
                Spacer(minLength: 0)
                if m.ack { Text("ACK").font(.system(size: 9, weight: .heavy)).opacity(0.85) }
                if let a = m.placeAim { Image(systemName: a == .avoid ? "exclamationmark.triangle" : "mappin").font(.system(size: 10)) }
                // sent lately: how it's doing, so nobody taps it again to be sure
                if let h = last {
                    let badge = ReceiptBadge.of(h, escort.receipts(h, mine: mine), through: escort.through[h.id] != nil)
                    Text(badge.0).font(.system(size: 10, weight: .heavy)).foregroundStyle(badge.1)
                        .padding(.horizontal, 4).padding(.vertical, 1)
                        .background(Capsule().fill(Color.black.opacity(0.45)))
                }
            }
            .font(.caption.bold())
            .foregroundStyle(m.color.darkText ? Color.black : Color.white)
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: 34)
            .background(RoundedRectangle(cornerRadius: 10).fill(m.color.color))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.white, lineWidth: escort.placing?.id == m.id ? 3 : 0))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.yellow, lineWidth: last.map { escort.echo == $0.id } == true ? 3 : 0))
        }
        .buttonStyle(.plain)
    }
}

/// All the saved messages (send, edit, delete, move), a new one, and the
/// ones sent with who acknowledged them.
struct MessagesView: View {
    let riders: [String]
    var mine: LiveFeed.Escort?
    @ObservedObject private var escort = EscortSender.shared
    @ObservedObject private var saved = EscortMessages.shared
    @Environment(\.dismiss) private var dismiss
    @State private var editing: EscortMessage?
    @State private var composing = false
    private static var hm: DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = Units.current.clockPattern
        return f
    }

    var body: some View {
        List {
            Section {
                ToMenu(riders: riders)
                ForEach(saved.list) { m in
                    SendChip(m: m, mine: mine) { dismiss() }
                        .swipeActions(edge: .trailing) {
                            Button("Delete", role: .destructive) { saved.list.removeAll { $0.id == m.id } }
                            Button("Edit") { editing = m }.tint(.gray)
                        }
                        .listRowSeparator(.hidden)
                }
                .onMove { saved.list.move(fromOffsets: $0, toOffset: $1) }
                Button { composing = true } label: { Label("New message", systemImage: "plus") }
            } header: {
                Text("Send")
            } footer: {
                Text("A tap sends. Swipe one to edit or delete it; Edit to move them. Riders in your crews see these. ✓ sent, ✓✓ on their watch or phone, green once they have it (or acknowledged it).")
            }
            if !escort.sent.isEmpty {
                Section("Sent") {
                    ForEach(escort.sent) { h in
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(h.symbol) \(h.title) → \(h.to.map { $0.joined(separator: ", ") } ?? "everyone") · "
                                 + Self.hm.string(from: Date(timeIntervalSince1970: h.t)))
                                .font(.subheadline)
                            ReceiptLine(hint: h, receipts: escort.receipts(h, mine: mine), through: escort.through[h.id] != nil)
                        }
                    }
                }
            }
        }
        .navigationTitle("Messages")
        .toolbar {
            ToolbarItem(placement: .topBarLeading) { EditButton() }
            ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } }
        }
        .sheet(item: $editing) { m in NavigationStack { ComposerView(start: m, editing: true) } }
        .sheet(isPresented: $composing) { NavigationStack { ComposerView(start: nil, editing: false) { dismiss() } } }
    }
}

/// Writing a message (#171): text, one emoji, one of eight colors, and
/// whether it needs an acknowledgement, has a place, and is kept. The one
/// composer for an escort's messages and a rider's (unified messages, Dustin
/// 2026-12-29): a rider's (`rider`) has no place and isn't sent from here,
/// only saved to their list (QuickMessagesEditor).
struct ComposerView: View {
    let start: EscortMessage?
    let editing: Bool
    var sentIt: () -> Void = {}
    /// Writing one of the rider's own messages: it, and where it's saved.
    var rider: (start: QuickMessage, save: (QuickMessage) -> Void)? = nil
    @ObservedObject private var escort = EscortSender.shared
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var emoji = "💬"
    @State private var color = HintColor.blue
    @State private var ack = false
    /// A place picked on the map, and whether the rider goes there or keeps clear (Dustin 2026-12-24).
    @State private var place: EscortHint.Aim?
    @State private var keep = true

    var body: some View {
        Form {
            Section {
                TextField("Stop, look around", text: $text)
                    .onChange(of: text) { _, t in let f = EscortMessage.fit(t); if f != t { text = f } }
            } footer: {
                Text("Up to \(EscortMessage.maxText) characters, so it fits the watch in big type.")
            }
            MessageLookSections(emoji: $emoji, color: $color)
            // a rider's messages never ask for an acknowledgement (Dustin 2026-12-29): only Need help does
            if rider == nil {
                Section("Options") {
                    Toggle("Needs acknowledgement", isOn: $ack)
                    Picker("Place on the map", selection: $place) {
                        Text("None").tag(EscortHint.Aim?.none)
                        Text("Go here").tag(EscortHint.Aim?.some(.go))
                        Text("Keep clear").tag(EscortHint.Aim?.some(.avoid))
                    }
                    if !editing { Toggle("Save for next time", isOn: $keep) }
                }
            }
            Section {
                if let rider {
                    Button("Save") {
                        var m = rider.start
                        m.text = QuickMessage.clean(text)
                        m.emoji = emoji
                        m.color = color
                        m.ack = nil
                        rider.save(m)
                        dismiss()
                    }
                } else if editing {
                    Button("Save") {
                        EscortMessages.shared.save(made)
                        dismiss()
                    }
                } else {
                    Button(escort.hintTo.map { "Send to \($0)" } ?? "Send to everyone") {
                        let m = made
                        if keep { EscortMessages.shared.save(m) }
                        escort.send(m)
                        dismiss()
                        sentIt()
                    }
                    .disabled(!escort.on)
                }
            }
            .disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        .navigationTitle(editing ? "Edit message" : "New message")
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        .onAppear {
            if let q = rider?.start {
                text = q.text
                emoji = q.symbol
                color = q.tint
            }
            guard let s = start else { return }
            text = s.text
            emoji = s.emoji
            color = s.color
            ack = s.ack
            place = s.placeAim
        }
    }

    private var made: EscortMessage {
        var m = start ?? EscortMessage(text: "", emoji: emoji, color: color)
        m.text = text.trimmingCharacters(in: .whitespaces)
        m.emoji = emoji
        m.color = color
        m.ack = ack
        m.place = place != nil
        m.aim = place?.rawValue
        // edited into something else: no longer the old fixed hint
        if let k = m.kind, let fixed = EscortMessage.starting.first(where: { $0.kind == k }),
           fixed.text != m.text || fixed.placeAim != m.placeAim {
            m.kind = nil
        }
        return m
    }
}

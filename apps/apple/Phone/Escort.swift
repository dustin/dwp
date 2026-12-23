import CoreLocation
import DwpFeed
import SwiftUI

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
/// Hints (#164): one tap sends guidance to one rider or all it's with
/// (EscortHint), with the next batch, right away; Hazard and Head here are
/// placed with a tap on the map first. Riders who trust this escort see them.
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
    /// Hazard or Head here, waiting for a tap on the map to place it.
    @Published var placing: EscortHint.Kind?
    /// Who the next hint is for: nil, all it's with.
    @Published var hintTo: String?
    /// The last hint sent, and when it got through.
    @Published private(set) var lastHint: EscortHint?
    @Published private(set) var hintSentAt: Date?

    var on: Bool { info != nil }

    private var session = ""
    private var pending: [LivePoint] = []
    private var pendingHints: [EscortHint] = []
    private var lastT = 0.0
    private var background: CLBackgroundActivitySession?
    private var updates: Task<Void, Never>?
    private var loop: Task<Void, Never>?
    private var sending = false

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
        lastHint = nil
        hintSentAt = nil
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

    /// Send a hint now (with a place for Hazard and Head here).
    func hint(_ kind: EscortHint.Kind, at place: (lat: Double, lon: Double)? = nil) {
        guard on else { return }
        placing = nil
        let h = EscortHint(t: Date().timeIntervalSince1970.rounded(), kind: kind, to: hintTo.map { [$0] } ?? [], at: place)
        pendingHints.append(h)
        lastHint = h
        hintSentAt = nil
        Task { await send(ended: false) }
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
            let through = Set(hints.map(\.id))
            pendingHints.removeAll { through.contains($0.id) }
            if let l = lastHint, through.contains(l.id) { hintSentAt = Date() }
        case 400, 401, 403:
            struct Problem: Decodable { var error: String }
            refused = (try? JSONDecoder().decode(Problem.self, from: reply))?.error ?? "refused (\(status))"
            stopLocal()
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

    var body: some View {
        let riders = out.trails.shown.filter { !$0.finished && !$0.isReplay }.map(\.rider)
        Form {
            Section {
                TextField("Name, e.g. Walter's boat", text: $label)
                    .textInputAutocapitalization(.words)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 6), spacing: 8) {
                    ForEach(EscortIcon.choices, id: \.self) { i in
                        Text(i).font(.title2).frame(width: 40, height: 40)
                            .background(Circle().fill(i == icon ? Color.accentColor.opacity(0.35) : .clear))
                            .onTapGesture { icon = i }
                            .accessibilityAddTraits(i == icon ? .isSelected : [])
                    }
                }
                .padding(.vertical, 4)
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
                            Text(r.capitalized).foregroundStyle(.primary)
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
        .onAppear { with = Set(escort.info?.riders ?? []) }
    }
}

/// The live map's line about escort mode: a button to start it, or what
/// it's sharing and a Stop.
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
                HintBar(riders: info.riders)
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
        let with = escort.info.flatMap { $0.riders.isEmpty ? nil : "with " + $0.riders.map(\.capitalized).joined(separator: ", ") }
        let sent = escort.sentAt.map { "sent \(OutText.age(Date().timeIntervalSince($0))) ago" } ?? "starting…"
        return [with, sent].compactMap { $0 }.joined(separator: " · ")
    }
}

/// An escort's one-tap hints (#164, mockup row 3): who it's for, then a
/// chip each. Hazard and Head here ask for a tap on the map first.
struct HintBar: View {
    let riders: [String]
    @ObservedObject private var escort = EscortSender.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Menu {
                    Button(riders.count > 1 ? "All \(riders.count)" : "Everyone") { escort.hintTo = nil }
                    ForEach(riders, id: \.self) { r in Button(r.capitalized) { escort.hintTo = r } }
                } label: {
                    Label("To \(escort.hintTo?.capitalized ?? (riders.count > 1 ? "all \(riders.count)" : "everyone"))",
                          systemImage: "chevron.down")
                        .font(.caption.bold())
                }
                Spacer()
                Text(status).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 3), spacing: 6) {
                ForEach(EscortHint.Kind.allCases, id: \.self) { k in
                    Button {
                        if k.placed {
                            escort.placing = escort.placing == k ? nil : k
                        } else {
                            escort.hint(k)
                        }
                    } label: {
                        Text("\(k.emoji) \(k.words)").font(.caption.bold()).lineLimit(1).minimumScaleFactor(0.7)
                            .frame(maxWidth: .infinity, minHeight: 34)
                    }
                    .buttonStyle(.bordered)
                    .tint(escort.placing == k ? .yellow : .blue)
                }
            }
        }
    }

    private var status: String {
        if let k = escort.placing { return "Tap the map to place \(k.words.lowercased())" }
        guard let h = escort.lastHint, let k = h.known else { return "Riders who trust you see these" }
        guard let at = escort.hintSentAt else { return "\(k.words): sending…" }
        return "\(k.words) sent \(OutText.age(Date().timeIntervalSince(at))) ago"
    }
}

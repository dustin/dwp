import DwpFeed
import Foundation

/// Live position for followers: every 10 s while a run records, the points
/// since the server's `last` go to POST /app/live (live/app_live.py), signed
/// like run events. Anything that doesn't get through stays in the journal
/// and goes with the next batch, oldest first, so the trail fills in. The
/// last batch says `ended`. Nothing on screen waits on it.
///
/// Quick messages ("Going to be a while", "Need help") ride along: `say`
/// queues one and sends at once; each goes with every batch until dwp-api
/// lists its id, so one sent with no signal goes when there is. Pending
/// ones are kept in UserDefaults, so a crash doesn't lose them.
///
/// Riders nearby (Nearby) ride along too: while the radar or a Near field
/// wants them, each batch asks (`near`) and the
/// reply carries them, so a live run needs no requests of its own for it.
///
/// Shared by the watch and the phone: each app has its own `Recorder` with
/// `record`. While the paired watch records with live on (Pairing.watchLive),
/// the phone sends its points into the watch's session as a filler (dwp
/// #149): the server keeps them only where the watch has nothing, so
/// followers see one rider, from the phone when the watch loses its
/// connection.
@MainActor
final class LiveSender: ObservableObject {
    static let shared = LiveSender()
    static let api = AppAPI.app("live")
    static let every: Duration = .seconds(10)
    static let timeout: TimeInterval = 8

    /// When a batch last got through.
    @Published private(set) var sentAt: Date?
    /// Why live is off for this run (the server refused it).
    @Published private(set) var refused: String?
    /// Why the last try didn't get through (it keeps trying).
    @Published private(set) var failing: String?
    /// Quick messages not yet acknowledged, oldest first.
    @Published private(set) var pending: [LiveMessage] = []
    /// The last quick message the server took this run.
    @Published private(set) var lastSaid: LiveMessage?
    /// This run's messages of the last 10 min, with whose devices have them
    /// and who acknowledged them (the reply's `sent`, unified messages).
    @Published private(set) var sent: [EscortHint] = []

    /// The same message again this soon after it is the same message.
    static let sameAgainAfter: TimeInterval = 120
    /// The last message this run sent.
    private var lastSent: LiveMessage?

    private var last = 0
    private var limit = Live.maxPoints
    /// After a 400 (dwp-api couldn't read a batch), the next try waits till
    /// then: live sharing stays on, just not every tick (dwp #227).
    private var holdUntil: Date?
    static let holdAfterRefusal: TimeInterval = 120
    private var session: String?
    private var loop: Task<Void, Never>?
    private var sending = false
    #if os(iOS)
    private var fillSession: String?
    private var fillLast = 0
    #endif

    /// A run started (or came back after a crash: the server's `last` says
    /// where to pick up).
    func begin() {
        guard let id = Recorder.shared.record?.header.session else { return }
        if id != session {
            session = id
            last = 0
            sentAt = nil
            refused = nil
            holdUntil = nil
            failing = nil
            limit = Live.maxPoints
            lastSaid = nil
            sent = []
            pending = Self.loadPending(session: id)
            lastSent = pending.last
            Nearby.shared.begin()
        }
        loop?.cancel()
        loop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.send(ended: false)
                try? await Task.sleep(for: Self.every)
            }
        }
    }

    /// Send a quick message from the run now (and with every batch until
    /// the server has it). Turns Live on: followers can't read a message from
    /// a run they can't see. false: no run recording.
    @discardableResult
    func say(_ q: QuickMessage) -> Bool {
        guard let rec = Recorder.shared.record else { return false }
        #if os(iOS)
        if Pairing.watchLive { return false }  // the watch is the live one: send from there
        #endif
        if !rec.header.live { Recorder.shared.setLive(true) }
        if session != rec.header.session { begin() }
        let text = QuickMessage.clean(q.text)
        guard !text.isEmpty else { return false }
        let t = Date().timeIntervalSince1970.rounded()
        // The same message again this soon is the same message: a crown that
        // snaps back past the send point, or a second hold, must not alert
        // everyone again (2026-12-25: a loop sent Need help 30 times).
        if let p = lastSent, p.text == text, p.urgent == q.urgent, t - p.t < Self.sameAgainAfter { return true }
        let m = q.live(t: t)
        lastSent = m
        pending.append(m)
        savePending()
        // pinned on the run where it was sent, like a received escort message (Dustin 2026-12-24);
        // one taken back with Undo never gets here
        Recorder.shared.pinMessage("\(q.urgent ? "🆘" : "📤") Sent: \(text)", at: t)
        refused = nil  // a message is worth another try
        Task { await send(ended: false) }
        return true
    }

    /// Something about the run changed (its destination): tell followers now.
    func nudge() {
        guard session != nil else { return }
        Task { await send(ended: false) }
    }

    private static func loadPending(session: String) -> [LiveMessage] {
        let d = UserDefaults.standard
        guard d.string(forKey: "liveMessagesSession") == session, let data = d.data(forKey: "liveMessages") else { return [] }
        return (try? JSONDecoder().decode([LiveMessage].self, from: data)) ?? []
    }

    private func savePending() {
        let d = UserDefaults.standard
        d.set(session, forKey: "liveMessagesSession")
        d.set(try? JSONEncoder().encode(pending), forKey: "liveMessages")
    }

    /// The run stopped: send what's left with `ended` now, while the workout
    /// still keeps the app running (followers see the run end at once), then
    /// retry for a while if that didn't get through. The upload carries the
    /// whole track anyway.
    func finish() async {
        loop?.cancel()
        loop = nil
        Nearby.shared.end()
        if await send(ended: true) { return }
        loop = Task { [weak self] in
            for i in 0..<40 {
                try? await Task.sleep(for: .seconds(i == 0 ? 3 : 30))
                let done = await self?.send(ended: true) ?? true
                if done { return }
            }
        }
    }

    /// The next batch, signed, built from the recorder's points and nothing
    /// kept: holding the run across a network wait would make the recorder
    /// copy every point on its next fix.
    private func batch(ended: Bool) -> (body: Data, sig: String, last: Int?, more: Bool, said: [LiveMessage], asked: Bool, acks: [String])?? {
        guard refused == nil, let rec = Recorder.shared.record, rec.header.session == session,
              rec.header.live else { return .some(nil) }
        #if os(iOS)
        if Pairing.watchLive && (!ended || last == 0) { return .some(nil) }  // the watch is the live one
        #endif
        let points = Live.points(rec, after: last, limit: limit)
        let more = points.count == limit
        let said = Array(pending.prefix(20))  // dwp-api's cap per batch
        // No new fix for a while (GPS out): say we're still recording.
        let alive = points.isEmpty && !ended ? Live.alive(rec, now: Date().timeIntervalSince1970) : nil
        let acks = Array(Nearby.shared.acks.prefix(20))  // dwp-api's cap per batch
        let got = Array(Nearby.shared.got.prefix(20))
        if points.isEmpty && said.isEmpty && alive == nil && acks.isEmpty && got.isEmpty && !ended { return .some(nil) }
        guard let id = Identity.load() else { return nil }
        var body = LiveBody(key: id.publicKey, session: rec.header.session, spot: rec.header.spot,
                            started: rec.header.started, points: points, ended: ended && !more, messages: said,
                            foil: rec.header.foil, board: rec.header.board, destination: rec.header.destination,
                            emoji: MapEmoji.current(), near: ended ? nil : Nearby.shared.ask, alive: alive,
                            downwind: rec.header.downwind,
                            activity: rec.header.activity ?? "sup_foil",  // nil: a SUP foil, as before the choice
                            route: LiveRoute.field(picked: rec.header.destination?.route, now: Recorder.shared.route),
                            acks: acks, got: got, pins: rec.pins)
        if TestMode.on { body.test = true }
        guard let data = try? JSONEncoder().encode(body), let sig = try? id.key.signature(for: data) else {
            return nil
        }
        return (data, sig.base64EncodedString(), points.last?.t, more, said, body.near != nil, acks + got)
    }

    /// true: nothing more to send.
    @discardableResult
    private func send(ended: Bool) async -> Bool {
        guard !sending else { return false }
        if !ended, let h = holdUntil, Date() < h { return false }
        sending = true
        defer { sending = false }
        #if os(iOS)
        if Pairing.watchLive && !ended { return await fill() }
        #endif
        while true {
            guard let made = batch(ended: ended) else { return false }  // no key yet: later
            guard let b = made else { return true }                      // nothing to send
            var req = URLRequest(url: Self.api)
            req.httpMethod = "POST"
            req.httpBody = b.body
            req.timeoutInterval = Self.timeout
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue(b.sig, forHTTPHeaderField: "X-Signature")
            req.setValue(DeviceAbout.agent, forHTTPHeaderField: "User-Agent")
            let got: (Data, URLResponse)
            do { got = try await URLSession.shared.data(for: req) } catch {
                failing = "no connection"
                if b.asked { Nearby.shared.missed() }
                return false
            }
            let reply = got.0
            guard let status = (got.1 as? HTTPURLResponse)?.statusCode else { return false }
            failing = status == 200 ? nil : "HTTP \(status)"
            switch status {
            case 200:
                let r = try? JSONDecoder().decode(Reply.self, from: reply)
                if !b.acks.isEmpty { Nearby.shared.told(b.acks) }  // acknowledged and taken
                // what crew-mates sent this rider, riders and escorts alike
                Nearby.shared.took(crew: r?.crew ?? [])
                if let s = r?.sent { sent = s } else if r != nil { sent = [] }
                if b.asked {
                    if let near = r?.near { Nearby.shared.took(near) } else { Nearby.shared.missed() }
                }
                if let l = r?.last {
                    last = max(last, Int(l))
                } else if let t = b.last {
                    last = max(last, t)
                }
                // what it has, and what it can't take (no words): neither is sent again
                let took = Set(r?.messages ?? (b.said.isEmpty ? [] : b.said.map(\.id)))
                    .union((r?.left_out ?? []).map(\.id))
                if !took.isEmpty {
                    lastSaid = b.said.last(where: { took.contains($0.id) }) ?? lastSaid
                    pending.removeAll { took.contains($0.id) }
                    savePending()
                    if !pending.isEmpty { continue }
                }
                sentAt = Date()
                if !b.more { return true }
            case 413:
                limit = max(60, limit / 2)  // smaller batches
            case 401, 403:  // not linked, banned, the session ended or taken: stop sharing this run
                let why = (try? JSONDecoder().decode(Problem.self, from: reply))?.error
                refused = why ?? "refused (\(status))"
                return true
            case 400:
                // dwp-api couldn't read the batch (an app and server that
                // disagree): no reason to leave the map; try again in a while
                let why = (try? JSONDecoder().decode(Problem.self, from: reply))?.error
                failing = "HTTP 400: " + (why ?? "refused")
                holdUntil = Date().addingTimeInterval(Self.holdAfterRefusal)
                return false
            default:
                return false  // 429, 5xx: next tick
            }
        }
    }

    #if os(iOS)
    /// The next filler batch for the watch's session, signed, built like
    /// `batch` (nothing kept across the network wait).
    private func fillBatch(watch: String) -> (body: Data, sig: String, last: Int?, more: Bool)?? {
        guard let rec = Recorder.shared.record, rec.header.session == session, rec.header.live else { return .some(nil) }
        let points = Live.points(rec, after: fillLast, limit: limit)
        if points.isEmpty { return .some(nil) }
        guard let id = Identity.load() else { return nil }
        var body = LiveBody(key: id.publicKey, session: watch, spot: nil, started: rec.header.started,
                            points: points, ended: false, filler: true)
        if TestMode.on { body.test = true }
        guard let data = try? JSONEncoder().encode(body), let sig = try? id.key.signature(for: data) else {
            return nil
        }
        return (data, sig.base64EncodedString(), points.last?.t, points.count == limit)
    }

    /// This run's points into the watch's live session (dwp #149), after
    /// the server's `last` for it: the server drops those the watch has
    /// covered. Nothing to show for it: the watch is the live one. true:
    /// nothing more to send; false: next tick (that includes the watch's
    /// session not being there yet).
    private func fill() async -> Bool {
        guard let watch = Pairing.watchRecording else { return true }
        if watch != fillSession {
            fillSession = watch
            fillLast = 0
        }
        while true {
            guard let made = fillBatch(watch: watch) else { return false }
            guard let b = made else { return true }
            var req = URLRequest(url: Self.api)
            req.httpMethod = "POST"
            req.httpBody = b.body
            req.timeoutInterval = Self.timeout
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue(b.sig, forHTTPHeaderField: "X-Signature")
            req.setValue(DeviceAbout.agent, forHTTPHeaderField: "User-Agent")
            guard let got = try? await URLSession.shared.data(for: req),
                  let status = (got.1 as? HTTPURLResponse)?.statusCode else { return false }
            switch status {
            case 200:
                let l = (try? JSONDecoder().decode(Reply.self, from: got.0))?.last
                fillLast = max(fillLast, Int(l ?? 0), b.last ?? 0)
                if !b.more { return true }
            case 413:
                limit = max(60, limit / 2)
            default:
                return false
            }
        }
    }
    #endif

    private struct Reply: Decodable {
        var last: Double?  // the server stores REAL
        var messages: [String]?  // ids of the quick messages it has
        var near: LiveFeed?  // riders nearby, when the batch asked
        var crew: [LiveFeed.Escort]?  // what crew-mates sent this rider (unified messages)
        var sent: [EscortHint]?  // this run's own messages, with receipts
        var left_out: [LeftOut]?  // messages it can't take (dwp #227), not to send again
    }

    private struct LeftOut: Decodable {
        var id: String
    }

    private struct Problem: Decodable {
        var error: String
    }
}

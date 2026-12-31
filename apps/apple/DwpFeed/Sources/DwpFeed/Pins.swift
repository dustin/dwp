import Foundation

// Pins on a run (dwp #192): the ones the watch's Action button dropped and
// the ones the rider added afterwards, with notes. run.json's pins are the
// published ones; the rider's changes go as pin:<id> edits through the
// edit queue (Edits.swift, live/API.md "Edits"), and show at once over the
// published pins until they're settled (PinEdits.shown).
// Held to testcases/pin-edits.json. Android: feed/Pins.kt.

extension RunDetail {
    /// A pin as run.json has it: id is what an edit names (a recorded pin's
    /// epoch milliseconds, or an added pin's UUID); km and speed are the
    /// nearest reading's, nil outside the kept track.
    public struct Pin: Codable, Sendable, Equatable, Identifiable {
        public var id: String
        public var t: Double
        public var lat: Double
        public var lon: Double
        public var name: String?
        public var note: String?
        public var moved: Bool?
        public var added: Bool?
        /// One emoji, nil for 📍.
        public var icon: String?
        /// More than the title (note): nil for none.
        public var description: String?
        /// An added pin's: on the track (at the reading nearest its time,
        /// moving along it as a recorded pin does) or off it (anywhere,
        /// its time set apart). Recorded pins are always on it.
        public var onTrack: Bool?
        public var km: Double?
        public var speed: Double?

        public init(id: String, t: Double, lat: Double, lon: Double, name: String? = nil, note: String? = nil,
                    moved: Bool? = nil, added: Bool? = nil, icon: String? = nil, description: String? = nil, onTrack: Bool? = nil,
                    km: Double? = nil, speed: Double? = nil) {
            self.id = id
            self.t = t
            self.lat = lat
            self.lon = lon
            self.name = name
            self.note = note
            self.moved = moved
            self.added = added
            self.icon = icon
            self.description = description
            self.onTrack = onTrack
            self.km = km
            self.speed = speed
        }

        enum CodingKeys: String, CodingKey {
            case id, lat, lon, name, note, moved, added, icon, description, km, speed
            case t = "tsi"
            case onTrack = "on_track"
        }

        public var isAdded: Bool { added ?? false }
        /// Whether it moves along the track (every recorded pin does).
        public var isOnTrack: Bool { !isAdded || (onTrack ?? false) }
        /// What it shows as on a map.
        public var shownIcon: String { icon ?? PinEdits.defaultIcon }

        /// What the watch or phone named it, when that says more than a press's
        /// "Marked 10:42:07": a message sent or received during the run (#251).
        public var recordedName: String? {
            guard let n = name?.trimmingCharacters(in: .whitespaces), !n.isEmpty, !n.hasPrefix("Marked ") else { return nil }
            return n
        }

        /// Its title: the rider's note, else what it was recorded as.
        public var title: String? { note ?? recordedName }
    }
}

public enum PinEdits {
    /// Characters in a pin's note, as the bot keeps it (edits.PIN_NOTE_MAX).
    public static let noteMax = 200

    /// A note as it's sent: trimmed, blank for none, at most noteMax.
    public static func clean(_ note: String?) -> String? {
        let s = (note ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return s.isEmpty ? nil : String(s.prefix(noteMax))
    }

    /// Characters in a pin's description (edits.PIN_DESCRIPTION_MAX).
    public static let descriptionMax = 1000

    /// A description as it's sent: trimmed, blank for none, at most descriptionMax.
    public static func cleanDescription(_ s: String?) -> String? {
        let v = (s ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return v.isEmpty ? nil : String(v.prefix(descriptionMax))
    }

    /// The pin's description.
    public static func description(run: String, pin: RunDetail.Pin, to text: String?) -> Edit {
        edit(run, pin.id, from: ["description": .name(pin.description)], to: ["description": .name(cleanDescription(text))])
    }

    /// A pin with no icon of its own shows this.
    public static let defaultIcon = "📍"
    /// Quick picks for a pin's icon; any one emoji goes.
    public static let iconChoices = ["📍", "🐋", "🐢", "🐬", "🦈", "🪸", "🌊", "⚠️", "⭐", "🏄"]
    /// Code points in one icon at most (edits.PIN_ICON_MAX).
    public static let iconMax = 8

    /// Whether this is one emoji as the bot takes it: at most iconMax code
    /// points, none ASCII, no spaces; blank (none) counts.
    public static func isIcon(_ s: String?) -> Bool {
        let v = (s ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return v.unicodeScalars.count <= iconMax && !v.unicodeScalars.contains { $0.isASCII || $0.properties.isWhitespace }
    }

    /// An icon as it's sent: trimmed, 📍 or blank as none.
    public static func cleanIcon(_ s: String?) -> String? {
        let v = (s ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return v.isEmpty || v == defaultIcon ? nil : v
    }

    /// The pin's icon.
    public static func icon(run: String, pin: RunDetail.Pin, to icon: String?) -> Edit {
        edit(run, pin.id, from: ["icon": .name(pin.icon)], to: ["icon": .name(cleanIcon(icon))])
    }

    /// The pin's note.
    public static func note(run: String, pin: RunDetail.Pin, to note: String?) -> Edit {
        edit(run, pin.id, from: ["note": .name(pin.note)], to: ["note": .name(clean(note))])
    }

    /// A pin on the track moved along it: to the time of the reading
    /// nearest t. track: the run's readings, [(t, lat, lon)].
    public static func move(run: String, pin: RunDetail.Pin, to t: Double, track: [(t: Double, lat: Double, lon: Double)]) -> Edit {
        let at = track.min { abs($0.t - t) < abs($1.t - t) }?.t ?? t
        return edit(run, pin.id, from: ["t": .number(pin.t)], to: ["t": .number(at)])
    }

    /// An added pin off the track moved anywhere, at time t.
    public static func place(run: String, pin: RunDetail.Pin, lat: Double, lon: Double, t: Double) -> Edit {
        edit(run, pin.id, from: ["t": .number(pin.t), "lat": .number(pin.lat), "lon": .number(pin.lon)],
             to: ["t": .number(t), "lat": .number(lat), "lon": .number(lon)])
    }

    /// An added pin off the track given a time, where it is.
    public static func time(run: String, pin: RunDetail.Pin, to t: Double) -> Edit {
        edit(run, pin.id, from: ["t": .number(pin.t)], to: ["t": .number(t)])
    }

    /// An added pin put on the track (at the reading nearest its time) or
    /// taken off it (staying where it is).
    public static func onTrack(run: String, pin: RunDetail.Pin, _ on: Bool) -> Edit {
        edit(run, pin.id, from: ["on_track": .bool(pin.isOnTrack)], to: ["on_track": .bool(on)])
    }

    /// How near the track (meters) a pin placed by hand goes onto it.
    public static let snapMeters = 15.0

    /// The reading nearest a place, when it's within snapMeters.
    public static func snap(_ lat: Double, _ lon: Double,
                            _ track: [(t: Double, lat: Double, lon: Double)]) -> (t: Double, lat: Double, lon: Double)? {
        let k = cos(lat * .pi / 180)
        guard let r = track.min(by: { a, b in
            pow((a.lon - lon) * k, 2) + pow(a.lat - lat, 2) < pow((b.lon - lon) * k, 2) + pow(b.lat - lat, 2)
        }) else { return nil }
        let m = hypot((r.lon - lon) * k, r.lat - lat) * 111_195
        return m <= snapMeters ? r : nil
    }

    /// Deleted, or put back.
    public static func delete(run: String, pin: RunDetail.Pin, deleted: Bool) -> Edit {
        edit(run, pin.id, from: ["deleted": .bool(!deleted)], to: ["deleted": .bool(deleted)])
    }

    /// A pin added where the rider put it, with a new id; its time is the
    /// reading nearest the place. onTrack: put on that reading instead
    /// (the server keeps it there).
    public static func add(run: String, id: String = UUID().uuidString.lowercased(), lat: Double, lon: Double,
                           note: String?, track: [(t: Double, lat: Double, lon: Double)], onTrack: Bool = false) -> Edit {
        let t = nearest(lat, lon, track) ?? track.first?.t ?? 0
        let r = onTrack ? track.first { $0.t == t } : nil
        var to: [String: EditValue] = ["t": .number(t), "lat": .number(r?.lat ?? lat), "lon": .number(r?.lon ?? lon)]
        if r != nil { to["on_track"] = .bool(true) }
        if let n = clean(note) { to["note"] = .string(n) }
        return Edit(subject: .run, run: run, field: "pin:\(id)", from: .null, to: .object(to))
    }

    private static func edit(_ run: String, _ id: String, from: [String: EditValue], to: [String: EditValue]) -> Edit {
        Edit(subject: .run, run: run, field: "pin:\(id)", from: .object(from), to: .object(to))
    }

    /// The time of the reading nearest a place (flat, scaled by latitude).
    static func nearest(_ lat: Double, _ lon: Double, _ track: [(t: Double, lat: Double, lon: Double)]) -> Double? {
        let k = cos(lat * .pi / 180)
        return track.min { a, b in
            pow((a.lon - lon) * k, 2) + pow(a.lat - lat, 2) < pow((b.lon - lon) * k, 2) + pow(b.lat - lat, 2)
        }?.t
    }

    /// The run's pins with this device's unsettled pin edits on top, in
    /// the order they were made: what the run page shows.
    public static func shown(_ pins: [RunDetail.Pin], run: String, log: EditLog,
                             track: [(t: Double, lat: Double, lon: Double)]) -> [RunDetail.Pin] {
        let queued = log.sent.filter { $0.state == "queued" && $0.run == run }.reversed()
            .map { ($0.field, $0.to) }
        let waiting = log.outbox.filter { $0.run == run }.map { ($0.field, $0.to) }
        return apply(pins, edits: queued + waiting, track: track)
    }

    /// pins with edits (field, to) applied in order.
    public static func apply(_ pins: [RunDetail.Pin], edits: [(field: String, to: EditValue)],
                             track: [(t: Double, lat: Double, lon: Double)]) -> [RunDetail.Pin] {
        var byId: [String: RunDetail.Pin] = [:]
        var order: [String] = []
        var gone: Set<String> = []
        for p in pins {
            byId[p.id] = p
            order.append(p.id)
        }
        for (field, value) in edits where field.hasPrefix("pin:") {
            let id = String(field.dropFirst(4)).lowercased()
            guard let to = value.object else { continue }
            var p = byId[id]
            if p == nil {
                guard let t = to["t"]?.number, let lat = to["lat"]?.number, let lon = to["lon"]?.number else { continue }
                p = RunDetail.Pin(id: id, t: t, lat: lat, lon: lon, added: true, onTrack: to["on_track"]?.bool ?? false)
                order.append(id)
            }
            guard var pin = p else { continue }
            if let n = to["note"] { pin.note = n.string }
            if let i = to["icon"] { pin.icon = i.string }
            if let d = to["description"] { pin.description = d.string }
            if pin.isAdded, let on = to["on_track"]?.bool { pin.onTrack = on }
            let t = to["t"]?.number
            if let t { pin.t = t }
            if pin.isOnTrack, t != nil || to["on_track"] != nil {
                // On the track: at the reading nearest its time.
                if let r = track.min(by: { abs($0.t - pin.t) < abs($1.t - pin.t) }) {
                    pin.lat = r.lat
                    pin.lon = r.lon
                    if !pin.isAdded { pin.moved = true }
                }
            } else if let lat = to["lat"]?.number, let lon = to["lon"]?.number {
                pin.lat = lat
                pin.lon = lon
            }
            if t != nil || to["on_track"] != nil {
                pin.km = nil
                pin.speed = nil
            }
            if let d = to["deleted"]?.bool {
                if d { gone.insert(id) } else { gone.remove(id) }
            }
            byId[id] = pin
        }
        return order.compactMap { gone.contains($0) ? nil : byId[$0] }
            .enumerated().sorted { ($0.element.t, $0.offset) < ($1.element.t, $1.offset) }.map(\.element)
    }

    /// An edit in words, for the Edits list.
    /// A pin as a conflict says it is now: icon (📍 for none), title and
    /// time; deleted; gone when there's no such pin.
    public static func now(_ v: EditValue?) -> String {
        guard let o = v?.object else { return "gone" }
        if o["deleted"]?.bool == true { return "deleted" }
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "Pacific/Honolulu")
        let at = o["t"]?.number.map { "at " + f.string(from: Date(timeIntervalSince1970: $0)) }
        return [o["icon"]?.string ?? defaultIcon, o["note"]?.string, at].compactMap { $0 }.joined(separator: " ")
    }

    public static func what(_ e: Edit) -> String {
        let to = e.to.object ?? [:]
        let clock: (Double) -> String = { t in
            let f = DateFormatter()
            f.dateFormat = "HH:mm:ss"
            f.timeZone = TimeZone(identifier: "Pacific/Honolulu")
            return f.string(from: Date(timeIntervalSince1970: t))
        }
        if e.from == nil || e.from == .null {
            let at = to["t"]?.number.map { " at \(clock($0))" } ?? ""
            return "Add a pin" + (to["on_track"]?.bool == true ? " on the track" : "") + at + (to["note"]?.string.map { ": \($0)" } ?? "")
        }
        if let d = to["deleted"]?.bool { return d ? "Delete a pin" : "Put a pin back" }
        var parts: [String] = []
        if let o = to["on_track"]?.bool { parts.append(o ? "Put a pin on the track" : "Take a pin off the track") }
        if let t = to["t"]?.number { parts.append("Move a pin to \(clock(t))") }
        if let n = to["note"] { parts.append(n.string.map { "Pin title: \($0)" } ?? "Pin title removed") }
        if let i = to["icon"] { parts.append("Pin icon \(i.string ?? defaultIcon)") }
        if let d = to["description"] { parts.append(d.string == nil ? "Pin description removed" : "Pin description") }
        return parts.isEmpty ? "Pin" : parts.joined(separator: ", ")
    }
}

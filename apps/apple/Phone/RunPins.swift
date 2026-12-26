import DwpFeed
import MapKit
import SwiftUI

// The run page's pins (dwp #192): the ones the watch's Action button
// dropped and the ones added here, with notes. Tap one for its sheet (a
// note, a move along the track or, for an added pin, on the map, delete);
// Add pin places a new one anywhere on the map. Changes go through the
// edit queue and show at once (PinEdits.shown).
// Android: phone/.../RunPins.kt.

/// The run's readings as PinEdits takes them.
private func pinTrack(_ track: [TrackPoint]) -> [(t: Double, lat: Double, lon: Double)] {
    track.filter { !$0.synthetic }.map { (t: $0.t, lat: $0.lat, lon: $0.lon) }
}

struct PinsSection: View {
    let run: RunSummary
    /// run.json's pins, as published.
    let pins: [RunDetail.Pin]
    let track: [TrackPoint]
    @ObservedObject private var queue = EditQueue.shared
    @State private var open: RunDetail.Pin?
    @State private var adding = false

    var body: some View {
        let shown = PinEdits.shown(pins, run: run.id, log: queue.log, track: pinTrack(track))
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Heading("Pins")
                Spacer()
                if !track.isEmpty {
                    Button { adding = true } label: { Label("Add pin", systemImage: "mappin.and.ellipse") }
                        .font(.subheadline)
                }
            }
            if shown.isEmpty {
                Text("No pins on this run. The watch's Action button drops one; Add pin puts one anywhere.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            ForEach(shown) { p in
                Button { open = p } label: {
                    HStack(spacing: 8) {
                        Text(p.shownIcon + " " + PinRow.when(p)).font(.subheadline.monospacedDigit())
                        Spacer()
                        Text(p.note ?? "Add a title").lineLimit(1).font(.subheadline)
                            .foregroundStyle(p.note == nil ? HierarchicalShapeStyle.tertiary : .secondary)
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .sheet(item: $open) { p in
            PinSheet(run: run, pin: p, track: track)
                .presentationDetents([.large])
        }
        .fullScreenCover(isPresented: $adding) {
            PinPlacer(title: "Add a pin", track: track, start: nil) { place in
                // Put near the track: on it.
                let pts = pinTrack(track)
                queue.add([PinEdits.add(run: run.id, lat: place.latitude, lon: place.longitude, note: nil, track: pts,
                                        onTrack: PinEdits.snap(place.latitude, place.longitude, pts) != nil)])
            }
        }
    }
}

enum PinRow {
    /// "10:51:03 · 6.8 km", or the time alone when the km isn't known.
    static func when(_ p: RunDetail.Pin) -> String {
        RunText.clockSeconds(Date(timeIntervalSince1970: p.t)) + (p.km.map { String(format: " · %.1f km", $0) } ?? "")
    }
}

/// One pin: its note, moving it, deleting it.
struct PinSheet: View {
    @Environment(\.dismiss) private var dismiss
    let run: RunSummary
    let pin: RunDetail.Pin
    let track: [TrackPoint]
    @State private var note = ""
    @State private var details = ""
    /// The icon picked (nil: 📍), and the field for any other emoji.
    @State private var icon: String?
    @State private var otherIcon = ""
    /// Seconds from the pin's time: a move along the track, or (off it) a new time.
    @State private var shift = 0.0
    /// On the track (always, for a recorded pin).
    @State private var onTrack = true
    @State private var placing = false
    @State private var placed: CLLocationCoordinate2D?
    /// The little map's camera, kept at the rider's zoom as the pin moves.
    @State private var camera: MapCameraPosition = .automatic
    @State private var distance = 800.0

    /// How far the slider moves a recorded pin either way.
    static let reach = 120.0

    var body: some View {
        let points = track.filter { !$0.synthetic }
        let lo = max(-Self.reach, (points.first?.t ?? pin.t) - pin.t)
        let hi = min(Self.reach, (points.last?.t ?? pin.t) - pin.t)
        let at = points.min { abs($0.t - (pin.t + shift)) < abs($1.t - (pin.t + shift)) }
        let here = spot(at)
        NavigationStack {
            Form {
                // Where the pin is now on the track, following the slider.
                Section {
                    Map(position: $camera, interactionModes: [.pan, .zoom]) {
                        SpeedTrack(points: points)
                        Annotation("", coordinate: here, anchor: .bottom) {
                            Text(icon ?? PinEdits.defaultIcon).font(.system(size: 30))
                        }
                    }
                    .mapStyle(.hybrid)
                    .onMapCameraChange { ctx in distance = ctx.camera.distance }
                    .frame(height: 220)
                    .listRowInsets(EdgeInsets())
                }
                Section {
                    TextField("Title (Whale)", text: $note)
                        .onChange(of: note) { _, v in if v.count > PinEdits.noteMax { note = String(v.prefix(PinEdits.noteMax)) } }
                    TextField("Description (what happened)", text: $details, axis: .vertical)
                        .lineLimit(2...6)
                        .onChange(of: details) { _, v in
                            if v.count > PinEdits.descriptionMax { details = String(v.prefix(PinEdits.descriptionMax)) }
                        }
                } header: { Text("Title and description") }
                Section {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(PinEdits.iconChoices, id: \.self) { c in
                                let on = (icon ?? PinEdits.defaultIcon) == c
                                Button { icon = PinEdits.cleanIcon(c) } label: {
                                    Text(c).font(.system(size: 28)).padding(4)
                                        .background(on ? Color.accentColor.opacity(0.3) : .clear, in: RoundedRectangle(cornerRadius: 8))
                                }
                                .buttonStyle(.borderless)
                            }
                        }
                    }
                    TextField("Any emoji", text: $otherIcon)
                        .onChange(of: otherIcon) { _, v in
                            if !v.isEmpty, PinEdits.isIcon(v) { icon = PinEdits.cleanIcon(v) }
                        }
                } header: { Text("Icon") }
                if pin.isAdded {
                    Section {
                        Toggle("On the track", isOn: $onTrack)
                        if !onTrack {
                            Button("Move on the map…") { placing = true }
                            if placed != nil { Text("Moved; saved with Save.").font(.footnote).foregroundStyle(.secondary) }
                        }
                    } header: { Text("Place") } footer: {
                        Text(onTrack ? "On the track it's where you were at its time, and moves along the track."
                             : "Off the track it can go anywhere, with its time set apart.")
                    }
                }
                if lo < hi {
                    Section {
                        Slider(value: $shift, in: lo...hi, step: 1)
                            // A double tap puts it back where it was.
                            .simultaneousGesture(TapGesture(count: 2).onEnded { shift = 0 })
                            // Where it was: a mark under the slider.
                            .overlay(alignment: .bottomLeading) {
                                GeometryReader { g in
                                    let inset = 14.0  // the thumb's half width: the track's ends
                                    Capsule().fill(.orange).frame(width: 3, height: 8)
                                        .offset(x: inset + (g.size.width - 2 * inset) * (-lo / (hi - lo)) - 1.5,
                                                y: g.size.height - 2)
                                }
                                .allowsHitTesting(false)
                            }
                        HStack {
                            Text(onTrack ? at.map { RunText.clockSeconds(Date(timeIntervalSince1970: $0.t)) } ?? ""
                                 : RunText.clockSeconds(Date(timeIntervalSince1970: pin.t + shift)))
                            if shift != 0 {
                                Button("Reset") { shift = 0 }.font(.footnote.bold()).buttonStyle(.borderless)
                            }
                            Spacer()
                            Text(at.map { String(format: "%.1f km · ", $0.distance / 1000) + RunText.speed($0.speed) } ?? "")
                        }
                        .font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                    } header: { Text(onTrack ? "Move along the track" : "Time") } footer: {
                        Text("Up to 2 minutes either way. The orange mark is where it was; double-tap the slider or Reset to put it back.")
                    }
                }
                Section {
                    Button("Delete pin", role: .destructive) {
                        EditQueue.shared.add([PinEdits.delete(run: run.id, pin: pin, deleted: true)])
                        dismiss()
                    }
                }
            }
            .navigationTitle((icon ?? PinEdits.defaultIcon) + " " + PinRow.when(pin))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save") { save(at) }.bold() }
            }
        }
        .onAppear {
            note = pin.note ?? ""
            details = pin.description ?? ""
            onTrack = pin.isOnTrack
            icon = pin.icon
            if let i = pin.icon, !PinEdits.iconChoices.contains(i) { otherIcon = i }
            camera = .camera(MapCamera(centerCoordinate: CLLocationCoordinate2D(latitude: pin.lat, longitude: pin.lon),
                                       distance: distance))
        }
        .onChange(of: shift) { _, _ in follow() }
        .onChange(of: placed?.latitude) { _, _ in follow() }
        .onChange(of: onTrack) { _, _ in follow() }
        .fullScreenCover(isPresented: $placing) {
            PinPlacer(title: "Move the pin", track: track,
                      start: placed ?? CLLocationCoordinate2D(latitude: pin.lat, longitude: pin.lon)) { placed = $0 }
        }
    }

    /// Where the pin is now: on the track, the reading at; off it, where
    /// it was put.
    private func spot(_ at: TrackPoint?) -> CLLocationCoordinate2D {
        if onTrack, let at { return CLLocationCoordinate2D(latitude: at.lat, longitude: at.lon) }
        return placed ?? CLLocationCoordinate2D(latitude: pin.lat, longitude: pin.lon)
    }

    /// Keep the pin in the middle of the little map, at the zoom the rider left it.
    private func follow() {
        let points = track.filter { !$0.synthetic }
        let at = points.min { abs($0.t - (pin.t + shift)) < abs($1.t - (pin.t + shift)) }
        camera = .camera(MapCamera(centerCoordinate: spot(at), distance: distance))
    }

    private func save(_ at: TrackPoint?) {
        var edits: [Edit] = []
        if PinEdits.clean(note) != PinEdits.clean(pin.note) {
            edits.append(PinEdits.note(run: run.id, pin: pin, to: note))
        }
        if PinEdits.cleanDescription(details) != PinEdits.cleanDescription(pin.description) {
            edits.append(PinEdits.description(run: run.id, pin: pin, to: details))
        }
        if icon != pin.icon {
            edits.append(PinEdits.icon(run: run.id, pin: pin, to: icon))
        }
        let points = pinTrack(track)
        if pin.isAdded, onTrack != pin.isOnTrack {
            edits.append(PinEdits.onTrack(run: run.id, pin: pin, onTrack))
        }
        if onTrack {
            if let at, abs(at.t - pin.t) >= 0.5 { edits.append(PinEdits.move(run: run.id, pin: pin, to: at.t, track: points)) }
        } else if let p = placed {
            edits.append(PinEdits.place(run: run.id, pin: pin, lat: p.latitude, lon: p.longitude, t: pin.t + shift))
        } else if abs(shift) >= 0.5 {
            edits.append(PinEdits.time(run: run.id, pin: pin, to: pin.t + shift))
        }
        EditQueue.shared.add(edits)
        dismiss()
    }
}

/// The track in the run map's speed colors, so a point can be told by its color.
struct SpeedTrack: MapContent {
    let points: [TrackPoint]

    var body: some MapContent {
        ForEach(Array(RunMap.speedLines(SpeedChart.thin(points, to: 2000)).enumerated()), id: \.offset) { _, line in
            MapPolyline(coordinates: line.coords).stroke(line.color, lineWidth: 3)
        }
    }
}

/// A map with the run's track and a crosshair: pan it to where the pin goes.
struct PinPlacer: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let track: [TrackPoint]
    /// Where to start: the pin's place, or nil for the whole run.
    let start: CLLocationCoordinate2D?
    let onPlace: (CLLocationCoordinate2D) -> Void
    @State private var camera: MapCameraPosition = .automatic
    @State private var center: CLLocationCoordinate2D?

    var body: some View {
        NavigationStack {
            Map(position: $camera) {
                SpeedTrack(points: track.filter { !$0.synthetic })
            }
            .mapStyle(.hybrid)
            .onMapCameraChange(frequency: .continuous) { ctx in center = ctx.region.center }
            .overlay {
                Text("📍").font(.system(size: 34)).offset(y: -17).allowsHitTesting(false)
            }
            .overlay(alignment: .top) {
                Text("Move the map so the pin is where it goes.")
                    .font(.footnote).padding(8).background(.thinMaterial, in: Capsule()).padding(.top, 8)
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Put it here") {
                        if let c = center { onPlace(c) }
                        dismiss()
                    }
                    .bold()
                    .disabled(center == nil)
                }
            }
        }
        .onAppear {
            if let s = start {
                camera = .region(MKCoordinateRegion(center: s, latitudinalMeters: 600, longitudinalMeters: 600))
                center = s
            }
        }
    }
}

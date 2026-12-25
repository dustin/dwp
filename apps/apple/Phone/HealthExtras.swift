import CryptoKit
import DwpFeed
import Foundation
import HealthKit
import UIKit

/// What Apple Health knows about the rider's recent water workouts that a
/// GPX doesn't carry, sent to dwp-api (POST /app/health-extras,
/// api/src/API/Health.hs), which puts it on the run the workout overlaps: the
/// heart rate zones it was recorded with, that day's resting heart rate,
/// heart rate recovery, active energy, water temperature and the effort
/// score. Any workout counts, whatever recorded it (this app's watch,
/// Apple's Workout app, HealthFit), so runs the app didn't record get them
/// too. Only workouts that go with a run are sent: ones that overlap one
/// of the rider's runs (their published runs.csv, RunWindows) or a run in
/// the app's uploads, and the latest water workout of the last `fresh`
/// (today's run, before it's imported; dwp matches it once it is).
/// Nothing about other workouts leaves the phone.
///
/// Some of it only turns up after the run (recovery a minute or two later,
/// the effort when the rider rates it, resting heart rate later in the
/// day), so every pass looks at the last `lookback` of workouts again and
/// sends each one whose extras changed since it was last sent. A pass runs
/// when Health says a workout was saved (background delivery), when the
/// app comes to the front, and with the uploads' background refresh.
/// Nothing waits on it, and a phone not linked to a rider yet keeps them
/// until it is.
@MainActor
final class HealthExtras: ObservableObject {
    static let shared = HealthExtras()
    static let api = AppAPI.app("health-extras")
    static let lookback: TimeInterval = 14 * 86400
    /// The latest workout is sent if it ended this recently, run or not yet.
    static let fresh: TimeInterval = 12 * 3600
    /// Workouts per send, and per step of Send older workouts.
    static let batch = 25
    /// Water workouts; anything else Health has isn't a run.
    static let kinds: Set<HKWorkoutActivityType> = [.paddleSports, .surfingSports, .waterSports, .sailing]

    /// Every workout seen and where it stands: the You page draws from this.
    @Published private(set) var log: HealthLog
    /// The rider's published runs, for "on run" in the list.
    @Published private(set) var runs = RunWindows()
    /// Health was asked for (iOS doesn't say whether reading was allowed).
    @Published private(set) var asked = false
    @Published private(set) var working = false

    private let health = HKHealthStore()
    private let file: URL
    private var observing = false
    private var notLinkedUntil: Date?

    init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        file = base.appendingPathComponent("health-log.json")
        log = (try? JSONDecoder().decode(HealthLog.self, from: Data(contentsOf: file))) ?? HealthLog()
        NotificationCenter.default.addObserver(forName: Runs.linked, object: nil, queue: .main) { _ in
            Task { @MainActor in
                HealthExtras.shared.notLinkedUntil = nil
                await HealthExtras.shared.step()
            }
        }
    }

    private static var readTypes: Set<HKObjectType> {
        var t: Set<HKObjectType> = [HKObjectType.workoutType(), HKQuantityType(.heartRate),
                                    HKQuantityType(.restingHeartRate), HKQuantityType(.heartRateRecoveryOneMinute),
                                    HKQuantityType(.activeEnergyBurned), HKQuantityType(.waterTemperature)]
        if #available(iOS 18.0, *) {
            t.insert(HKQuantityType(.workoutEffortScore))
            t.insert(HKQuantityType(.estimatedWorkoutEffortScore))
        }
        return t
    }

    /// Once the phone is linked to a rider: ask for Health (iOS asks only
    /// once), watch for new workouts, and send. Called when the app comes
    /// to the front; never before the first frame.
    func start() {
        guard HKHealthStore.isHealthDataAvailable() else { return }
        Task {
            guard (try? await health.requestAuthorization(toShare: [], read: Self.readTypes)) != nil else { return }
            asked = true
            observe()
            await step()
        }
    }

    /// Health wakes the app when a workout is saved, even in the background.
    private func observe() {
        guard !observing else { return }
        observing = true
        let type = HKObjectType.workoutType()
        health.enableBackgroundDelivery(for: type, frequency: .immediate) { _, _ in }
        health.execute(HKObserverQuery(sampleType: type, predicate: nil) { _, done, _ in
            Task { @MainActor in
                await HealthExtras.shared.step()
                done()
            }
        })
    }

    /// Send workouts from `days` back (nil: all of them) that go with a run,
    /// beyond the usual look back, a batch at a time; it carries on from
    /// where it got to if the app is stopped.
    func sendOlder(days: Int?) {
        let since = days.map { Date().addingTimeInterval(-Double($0) * 86400) } ?? .distantPast
        log.backfill = HealthLog.Backfill(since: since)
        save()
        Task { await step() }
    }

    func cancelOlder() {
        log.backfill = nil
        save()
    }

    /// One pass: the last `lookback` of workouts, then a step of Send older
    /// workouts if one is going. Sends whatever changed.
    func step() async {
        guard !working, HKHealthStore.isHealthDataAvailable(),
              (notLinkedUntil ?? .distantPast) < Date() else { return }
        working = true
        defer { working = false }
        var bg = UIBackgroundTaskIdentifier.invalid
        bg = UIApplication.shared.beginBackgroundTask(withName: "health-extras") {
            UIApplication.shared.endBackgroundTask(bg)
        }
        defer { UIApplication.shared.endBackgroundTask(bg) }

        guard let published = await runWindows() else { return }
        runs = published
        var windows = published
        // Runs the app has (recorded or shared), imported or not yet.
        windows.runs += Uploads.shared.log.uploads.compactMap { u in
            guard u.state != .failed, let s = u.summary?.start, let e = u.summary?.end else { return nil }
            return RunSpan(start: s.timeIntervalSince1970, end: e.timeIntervalSince1970)
        }
        let recentStart = Date().addingTimeInterval(-Self.lookback)
        let recent = await workouts(from: recentStart, to: nil)  // newest first
        let latest = recent.first(where: Self.isWater).flatMap { $0.endDate > Date().addingTimeInterval(-Self.fresh) ? $0.uuid : nil }
        guard await process(recent, windows: windows, latest: latest) else { return save() }
        log.checked = Date()
        save()

        // Send older workouts, a batch per loop, saved as it goes.
        while var b = log.backfill {
            let older = Array(await workouts(from: b.since, to: recentStart).reversed())  // oldest first
                .filter { Self.isWater($0) || windows.covers(start: $0.startDate, end: $0.endDate) }
            b.total = older.count
            let next = Array(older.dropFirst(b.done).prefix(Self.batch))
            if next.isEmpty {
                log.backfill = nil
                save()
                break
            }
            guard await process(next, windows: windows, latest: nil) else { return save() }
            b.done += next.count
            log.backfill = b
            save()
        }
    }

    /// Note each workout in the log and send those that go with a run and
    /// changed. false: sending failed, try again later.
    private func process(_ ws: [HKWorkout], windows: RunWindows, latest: UUID?) async -> Bool {
        var changed: [Workout] = []
        for w in ws {
            // Any workout during a run goes (another workout app taking over
            // shows that way); only water ones are listed otherwise.
            let during = windows.covers(start: w.startDate, end: w.endDate)
            guard Self.isWater(w) || during else { continue }
            let wanted = w.uuid == latest || during
            // Only workouts that are sent are read further.
            let out = wanted ? await extras(w) : nil
            let hash = out.flatMap { try? JSONEncoder.sorted.encode($0) }
                .map { SHA256.hash(data: $0).map { String(format: "%02x", $0) }.joined() } ?? ""
            log.take(HealthLog.Item(id: w.uuid.uuidString, start: w.startDate, end: w.endDate,
                                    source: Self.source(w), chips: out.map { Self.chips($0.extras) } ?? [],
                                    hash: hash, wanted: wanted))
            if let out, log.items[out.id]?.sent != hash { changed.append(out) }
        }
        for i in stride(from: 0, to: changed.count, by: Self.batch) {
            let chunk = Array(changed[i..<min(i + Self.batch, changed.count)])
            guard await send(chunk) else { return false }
            for w in chunk { log.markSent(w.id, hash: log.items[w.id]?.hash ?? "") }
        }
        return true
    }

    private func save() {
        if let data = try? JSONEncoder().encode(log) { try? data.write(to: file, options: .atomic) }
    }

    static func chips(_ x: Extras) -> [String] {
        var c: [String] = []
        if x.zones != nil { c.append("Zones") }
        if let v = x.resting_hr { c.append("Resting \(Int(v.rounded()))") }
        if let v = x.hr_recovery { c.append("Recovery \(Int(v.rounded()))") }
        if let v = x.effort { c.append("Effort \(Int(v.rounded()))") }
        if let v = x.water_temp_c { c.append(String(format: "%.1f °C", v)) }
        if let v = x.active_kcal { c.append("\(Int(v.rounded())) kcal") }
        return c
    }

    static func source(_ w: HKWorkout) -> String {
        let src = w.sourceRevision.source
        return src.bundleIdentifier.hasPrefix("com.apple") ? "Workout"
            : src.bundleIdentifier.hasPrefix("pro.downwind") ? "Downwind Pro" : src.name
    }

    /// The rider's runs (runs.csv on the CDN), or the last copy when it
    /// can't be fetched; nil when there's neither or the phone isn't linked.
    private func runWindows() async -> RunWindows? {
        guard let a = Runs.shared.log.account, a.status == "linked", let rider = a.name else { return nil }
        let cache = file.deletingLastPathComponent().appendingPathComponent("run-windows-\(rider).json")
        let url = GearStore.base.appendingPathComponent("rider=\(rider)").appendingPathComponent("runs.csv")
        var req = URLRequest(url: url)
        req.timeoutInterval = 10
        if let (data, resp) = try? await URLSession.shared.data(for: req),
           (resp as? HTTPURLResponse)?.statusCode == 200,
           let text = String(data: data, encoding: .utf8) {
            let w = RunWindows.from(csv: text)
            try? JSONEncoder().encode(w).write(to: cache, options: .atomic)
            return w
        }
        return try? JSONDecoder().decode(RunWindows.self, from: Data(contentsOf: cache))
    }

    static func isWater(_ w: HKWorkout) -> Bool { kinds.contains(w.workoutActivityType) }

    /// Workouts of any kind that started from `from` until `to` (nil: now), newest first.
    private func workouts(from: Date, to: Date?) async -> [HKWorkout] {
        let q = HKSampleQueryDescriptor(
            predicates: [.workout(HKQuery.predicateForSamples(withStart: from, end: to))],
            sortDescriptors: [SortDescriptor(\.endDate, order: .reverse)])
        return (try? await q.result(for: health)) ?? []
    }

    // MARK: what's sent (api/src/API/Health.hs)

    struct Zone: Codable, Equatable {
        var lower: Double?
        var upper: Double?
        var seconds: Double
    }

    struct Extras: Codable, Equatable {
        var resting_hr: Double?
        var hr_recovery: Double?
        var active_kcal: Double?
        var water_temp_c: Double?
        var effort: Double?
        var zones: [Zone]?
        /// What kind of workout ("paddle", "surf", "dive", "type 52"...).
        var activity: String?
        /// The workout's events: pauses, resumes, segments (epoch seconds).
        var events: [Event]?
        /// Stretches of over a minute with no heart rate in Health, from any
        /// source, inside the workout: [from, to] epoch seconds.
        var hr_gaps: [[Double]]?
    }

    struct Event: Codable, Equatable {
        var t: Double
        var type: String
    }

    static func activity(_ t: HKWorkoutActivityType) -> String {
        switch t {
        case .paddleSports: return "paddle"
        case .surfingSports: return "surf"
        case .waterSports: return "water"
        case .sailing: return "sail"
        case .swimming: return "swim"
        case .underwaterDiving: return "dive"
        case .walking: return "walk"
        case .running: return "run"
        case .cycling: return "cycle"
        case .other: return "other"
        default: return "type \(t.rawValue)"
        }
    }

    static func event(_ t: HKWorkoutEventType) -> String {
        switch t {
        case .pause: return "pause"
        case .resume: return "resume"
        case .lap: return "lap"
        case .marker: return "marker"
        case .motionPaused: return "motion paused"
        case .motionResumed: return "motion resumed"
        case .segment: return "segment"
        case .pauseOrResumeRequest: return "pause or resume asked"
        @unknown default: return "event \(t.rawValue)"
        }
    }

    /// Over a minute with no heart rate sample inside the workout.
    private func hrGaps(_ w: HKWorkout) async -> [[Double]] {
        let q = HKSampleQueryDescriptor(
            predicates: [.quantitySample(type: HKQuantityType(.heartRate),
                                         predicate: HKQuery.predicateForSamples(withStart: w.startDate, end: w.endDate))],
            sortDescriptors: [SortDescriptor(\.startDate)])
        let times = ((try? await q.result(for: health)) ?? []).map { $0.startDate.timeIntervalSince1970 }
        let edges = [w.startDate.timeIntervalSince1970] + times + [w.endDate.timeIntervalSince1970]
        return Array(zip(edges, edges.dropFirst()).filter { $1 - $0 > 60 }.map { [$0.rounded(), $1.rounded()] }.prefix(100))
    }

    struct Workout: Codable, Equatable {
        var id: String
        var start: String
        var end: String
        var source: String?
        var extras: Extras
    }

    private static let bpm = HKUnit.count().unitDivided(by: .minute())

    private func extras(_ w: HKWorkout) async -> Workout {
        let iso = ISO8601DateFormatter()
        var x = Extras()
        x.active_kcal = w.statistics(for: HKQuantityType(.activeEnergyBurned))?.sumQuantity()?.doubleValue(for: .kilocalorie())
        x.water_temp_c = await average(.waterTemperature, from: w.startDate, to: w.endDate, unit: .degreeCelsius())
        let day = Calendar.current.dateInterval(of: .day, for: w.startDate)
        if let day {
            x.resting_hr = await average(.restingHeartRate, from: day.start, to: day.end, unit: Self.bpm)
        }
        x.hr_recovery = await latest(HKQuery.predicateForSamples(withStart: w.endDate,
                                                                  end: w.endDate.addingTimeInterval(15 * 60)),
                                     .heartRateRecoveryOneMinute, unit: Self.bpm)
        if #available(iOS 18.0, *) {
            let related = HKQuery.predicateForWorkoutEffortSamplesRelated(workout: w, activity: nil)
            x.effort = await latest(related, .workoutEffortScore, unit: .appleEffortScore())
            if x.effort == nil {
                x.effort = await latest(related, .estimatedWorkoutEffortScore, unit: .appleEffortScore())
            }
        }
        #if !NO_HEALTH_ZONES  // CI's Xcode has no iOS 27 SDK yet
        if #available(iOS 27.0, *), let g = w.zoneGroupsByType?[HKQuantityType(.heartRate)] {
            x.zones = g.zoneDurations.map {
                Zone(lower: $0.zone.minimum?.doubleValue(for: Self.bpm),
                     upper: $0.zone.maximum?.doubleValue(for: Self.bpm),
                     seconds: $0.duration.rounded())
            }
        }
        #endif
        x.activity = Self.activity(w.workoutActivityType)
        let evs = (w.workoutEvents ?? []).prefix(100).map {
            Event(t: $0.dateInterval.start.timeIntervalSince1970.rounded(), type: Self.event($0.type))
        }
        x.events = evs.isEmpty ? nil : Array(evs)
        let gaps = await hrGaps(w)
        x.hr_gaps = gaps.isEmpty ? nil : gaps
        return Workout(id: w.uuid.uuidString, start: iso.string(from: w.startDate), end: iso.string(from: w.endDate),
                       source: Self.source(w), extras: x)
    }

    private func average(_ id: HKQuantityTypeIdentifier, from: Date, to: Date, unit: HKUnit) async -> Double? {
        let q = HKStatisticsQueryDescriptor(
            predicate: .quantitySample(type: HKQuantityType(id),
                                       predicate: HKQuery.predicateForSamples(withStart: from, end: to)),
            options: .discreteAverage)
        return (try? await q.result(for: health))?.averageQuantity()?.doubleValue(for: unit)
    }

    private func latest(_ predicate: NSPredicate, _ id: HKQuantityTypeIdentifier, unit: HKUnit) async -> Double? {
        let q = HKSampleQueryDescriptor(
            predicates: [.quantitySample(type: HKQuantityType(id), predicate: predicate)],
            sortDescriptors: [SortDescriptor(\.endDate, order: .reverse)], limit: 1)
        return (try? await q.result(for: health))?.first?.quantity.doubleValue(for: unit)
    }

    // MARK: sending

    private struct Body: Encodable {
        var key: String
        var workouts: [Workout]
    }

    private struct Problem: Decodable {
        var error: String
    }

    /// true: the server has them (or refused them for good).
    private func send(_ ws: [Workout]) async -> Bool {
        guard let id = Identity.load(),
              let body = try? JSONEncoder().encode(Body(key: id.publicKey, workouts: ws)),
              let sig = try? id.key.signature(for: body) else { return false }
        var req = URLRequest(url: Self.api)
        req.httpMethod = "POST"
        req.httpBody = body
        req.timeoutInterval = FeedClient.timeout
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(sig.base64EncodedString(), forHTTPHeaderField: "X-Signature")
        req.setValue(DeviceAbout.agent, forHTTPHeaderField: "User-Agent")
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let status = (resp as? HTTPURLResponse)?.statusCode else { return false }
        if status == 400, let why = try? JSONDecoder().decode(Problem.self, from: data), why.error.contains("linked") {
            notLinkedUntil = Date().addingTimeInterval(3600)  // or until Runs.linked
            return false
        }
        // Another 400 won't get better by sending it again: count it as sent.
        return status == 200 || status == 400
    }
}

private extension JSONEncoder {
    static var sorted: JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = .sortedKeys
        return e
    }
}

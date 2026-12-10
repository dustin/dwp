import CryptoKit
import DwpFeed
import Foundation
import HealthKit
import UIKit

/// What Apple Health knows about the rider's recent water workouts that a
/// GPX doesn't carry, sent to dwp-api (POST /v1/health/extras,
/// live/app_health.py), which puts it on the run the workout overlaps: the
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
final class HealthExtras {
    static let shared = HealthExtras()
    static let api = URL(string: "https://api.downwind.pro/v1/health/extras")!
    static let lookback: TimeInterval = 14 * 86400
    /// The latest workout is sent if it ended this recently, run or not yet.
    static let fresh: TimeInterval = 12 * 3600
    /// Water workouts; anything else Health has isn't a run.
    static let kinds: Set<HKWorkoutActivityType> = [.paddleSports, .surfingSports, .waterSports, .sailing]

    private let health = HKHealthStore()
    private let file: URL
    /// Workout id -> a hash of what was last sent for it.
    private var sent: [String: String]
    private var working = false
    private var observing = false
    private var notLinkedUntil: Date?

    init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        file = base.appendingPathComponent("health-extras.json")
        sent = (try? JSONDecoder().decode([String: String].self, from: Data(contentsOf: file))) ?? [:]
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

    /// One pass over the recent workouts: send those whose extras changed.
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

        guard var windows = await runWindows() else { return }
        // Runs the app has (recorded or shared), imported or not yet.
        windows.spans += Uploads.shared.log.uploads.compactMap { u in
            guard u.state != .failed, let s = u.summary?.start, let e = u.summary?.end else { return nil }
            return [s.timeIntervalSince1970, e.timeIntervalSince1970]
        }
        let workouts = await recentWorkouts()  // newest first
        let latest = workouts.first.flatMap { $0.endDate > Date().addingTimeInterval(-Self.fresh) ? $0.uuid : nil }
        var changed: [(Workout, String)] = []
        for w in workouts where w.uuid == latest || windows.covers(start: w.startDate, end: w.endDate) {
            let out = await extras(w)
            guard let data = try? JSONEncoder.sorted.encode(out) else { continue }
            let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            if sent[out.id] != hash { changed.append((out, hash)) }
        }
        for chunk in stride(from: 0, to: changed.count, by: 25).map({ Array(changed[$0..<min($0 + 25, changed.count)]) }) {
            guard await send(chunk.map(\.0)) else { break }
            for (w, hash) in chunk { sent[w.id] = hash }
        }
        // Forget workouts too old to look at again.
        let keep = Set((await recentWorkouts()).map { $0.uuid.uuidString })
        sent = sent.filter { keep.contains($0.key) }
        if let data = try? JSONEncoder().encode(sent) { try? data.write(to: file, options: .atomic) }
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

    private func recentWorkouts() async -> [HKWorkout] {
        let since = HKQuery.predicateForSamples(withStart: Date().addingTimeInterval(-Self.lookback), end: nil)
        let water = NSCompoundPredicate(orPredicateWithSubpredicates:
            Self.kinds.map { HKQuery.predicateForWorkouts(with: $0) })
        let q = HKSampleQueryDescriptor(
            predicates: [.workout(NSCompoundPredicate(andPredicateWithSubpredicates: [since, water]))],
            sortDescriptors: [SortDescriptor(\.endDate, order: .reverse)], limit: 100)
        return (try? await q.result(for: health)) ?? []
    }

    // MARK: what's sent (live/app_health.py)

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
        let src = w.sourceRevision.source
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
        if #available(iOS 27.0, *), let g = w.zoneGroupsByType?[HKQuantityType(.heartRate)] {
            x.zones = g.zoneDurations.map {
                Zone(lower: $0.zone.minimum?.doubleValue(for: Self.bpm),
                     upper: $0.zone.maximum?.doubleValue(for: Self.bpm),
                     seconds: $0.duration.rounded())
            }
        }
        return Workout(id: w.uuid.uuidString, start: iso.string(from: w.startDate), end: iso.string(from: w.endDate),
                       source: src.bundleIdentifier.hasPrefix("com.apple") ? "Workout" : src.name,
                       extras: x)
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

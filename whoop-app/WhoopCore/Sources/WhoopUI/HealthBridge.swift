import Foundation
import WhoopCore
#if os(iOS)
import HealthKit
#endif

/// U6 — write metrics into Apple Health (HealthKit). iOS-only; no-ops on macOS build.
/// Requires NSHealthUpdateUsageDescription + the HealthKit capability/entitlement at deploy.
public final class HealthBridge {
  public static let shared = HealthBridge()
  public enum Provenance: String {
    case confirmedStandard = "confirmed_standard"
    case derivedFormula = "derived_formula"
    case heuristicSleepStage = "heuristic_sleep_stage"
    case userEntered = "user_entered"
  }
  public enum ExportPolicy {
    public static func canWriteHeartRate(source: String?) -> Bool { HealthExportPolicy.canWriteHeartRate(source: source) }
    public static func canWriteHRV(source: String?) -> Bool { HealthExportPolicy.canWriteHRV(source: source) }
    public static func canWriteRestingHR(source: String?) -> Bool { HealthExportPolicy.canWriteRestingHR(source: source) }
    public static func canWriteRespiratoryRate(source: String?) -> Bool { HealthExportPolicy.canWriteRespiratoryRate(source: source) }
    public static func canWriteBodyTemperature(source: String?) -> Bool { HealthExportPolicy.canWriteBodyTemperature(source: source) }
    public static func canWriteActiveEnergy(hrSource: String?) -> Bool { HealthExportPolicy.canWriteActiveEnergy(hrSource: hrSource) }
    public static var canWriteEstimatedVO2max: Bool { HealthExportPolicy.canWriteEstimatedVO2max }
  }
  #if os(iOS)
  private let store = HKHealthStore()
  private func metadata(_ provenance: Provenance, source: String? = nil) -> [String: Any] {
    var m: [String: Any] = ["WhoopLocalProvenance": provenance.rawValue, "WhoopLocalApp": "WhoopLocal"]
    if let source, !source.isEmpty { m["WhoopLocalSource"] = source }
    return m
  }
  #endif

  // Write telemetry — lets us verify writes are LANDING (auth granted + saved) without opening the Health app.
  public private(set) var writeOK = 0
  public private(set) var writeFail = 0
  public private(set) var lastWriteTS: Double = 0
  public private(set) var lastError: String? = nil
  #if os(iOS)
  private func done(_ ok: Bool, _ e: Error?) {
    DispatchQueue.main.async {
      if ok { self.writeOK += 1; self.lastWriteTS = Date().timeIntervalSince1970 }
      else { self.writeFail += 1; if let e = e { self.lastError = e.localizedDescription } }
    }
  }
  #endif

  public var isAvailable: Bool {
    #if os(iOS)
    return HKHealthStore.isHealthDataAvailable()
    #else
    return false
    #endif
  }
  /// Whether the user has granted us permission to WRITE any representative Health sample.
  public func shareAuthorized() -> Bool {
    #if os(iOS)
    return store.authorizationStatus(for: HKCategoryType(.sleepAnalysis)) == .sharingAuthorized
      || store.authorizationStatus(for: HKQuantityType(.heartRate)) == .sharingAuthorized
      || store.authorizationStatus(for: HKQuantityType(.activeEnergyBurned)) == .sharingAuthorized
      || store.authorizationStatus(for: HKQuantityType(.bodyMass)) == .sharingAuthorized
      || store.authorizationStatus(for: HKObjectType.workoutType()) == .sharingAuthorized
    #else
    return false
    #endif
  }
  public func requestAuth(shareVitals: Bool = true, shareSleep: Bool = true, shareActivity: Bool = true,
                          shareBody: Bool = true, readBody: Bool = true, readSteps: Bool = true,
                          _ completion: @escaping () -> Void = {}) {
    #if os(iOS)
    guard HKHealthStore.isHealthDataAvailable() else { completion(); return }
    var share = Set<HKSampleType>()
    if shareVitals {
      share.formUnion([
        HKQuantityType(.heartRate), HKQuantityType(.heartRateVariabilitySDNN),
        HKQuantityType(.restingHeartRate), HKQuantityType(.respiratoryRate),
        HKQuantityType(.bodyTemperature)
      ])
    }
    if shareActivity {
      share.formUnion([
        HKQuantityType(.activeEnergyBurned), HKQuantityType(.basalEnergyBurned),
        HKQuantityType(.stepCount), HKQuantityType(.vo2Max),
        HKQuantityType(.distanceWalkingRunning), HKQuantityType(.distanceCycling),
        HKObjectType.workoutType()
      ])
    }
    if shareBody { share.insert(HKQuantityType(.bodyMass)) }
    if shareSleep { share.insert(HKCategoryType(.sleepAnalysis)) }
    var read = Set<HKObjectType>()                               // READ back from other sources (InBody, scale, iPhone)
    if readBody {
      read.formUnion([HKQuantityType(.bodyMass), HKQuantityType(.bodyFatPercentage), HKQuantityType(.leanBodyMass)])
    }
    if readSteps { read.insert(HKQuantityType(.stepCount)) }
    guard !share.isEmpty || !read.isEmpty else { completion(); return }
    store.requestAuthorization(toShare: share, read: read) { _, _ in DispatchQueue.main.async { completion() } }
    #else
    completion()
    #endif
  }

  /// Read today's total step count (iPhone pedometer + any source) — fills gaps when the strap is off.
  public func readTodaySteps(_ completion: @escaping (Int) -> Void) {
    #if os(iOS)
    let start = Calendar.current.startOfDay(for: Date())
    let pred = HKQuery.predicateForSamples(withStart: start, end: Date())
    let q = HKStatisticsQuery(quantityType: HKQuantityType(.stepCount), quantitySamplePredicate: pred,
                              options: .cumulativeSum) { _, stats, _ in
      let n = stats?.sumQuantity()?.doubleValue(for: .count()) ?? 0
      DispatchQueue.main.async { completion(Int(n)) }
    }
    store.execute(q)
    #else
    completion(0)
    #endif
  }

  /// Read the latest body metrics from Apple Health when the user enabled the read-body scope.
  public func readBodyMetrics(_ completion: @escaping (Double?, Double?, Double?) -> Void) {
    #if os(iOS)
    let group = DispatchGroup()
    var weightKg: Double?
    var bodyFatPct: Double?
    var leanKg: Double?

    func latest(_ id: HKQuantityTypeIdentifier, _ unit: HKUnit, _ assign: @escaping (Double) -> Void) {
      group.enter()
      let sort = NSSortDescriptor(key: HKSampleSortIdentifierEndDate, ascending: false)
      let q = HKSampleQuery(sampleType: HKQuantityType(id), predicate: nil, limit: 1, sortDescriptors: [sort]) { _, samples, _ in
        if let s = samples?.first as? HKQuantitySample {
          assign(s.quantity.doubleValue(for: unit))
        }
        group.leave()
      }
      store.execute(q)
    }

    latest(.bodyMass, .gramUnit(with: .kilo)) { weightKg = $0 }
    latest(.bodyFatPercentage, .percent()) { bodyFatPct = $0 * 100.0 }
    latest(.leanBodyMass, .gramUnit(with: .kilo)) { leanKg = $0 }

    group.notify(queue: .main) { completion(weightKg, bodyFatPct, leanKg) }
    #else
    completion(nil, nil, nil)
    #endif
  }

  /// Write the night's vitals (called at wake / finalizeNight).
  public func writeNightly(hrvSDNN: Double?, rhr: Double?, resp: Double?, tempC: Double?,
                           hrvSource: String? = nil, rhrSource: String? = nil,
                           respSource: String? = nil, tempSource: String? = nil,
                           date: Date = Date()) {
    #if os(iOS)
    func save(_ id: HKQuantityTypeIdentifier, _ unit: HKUnit, _ v: Double?, _ provenance: Provenance, _ source: String?) {
      guard let v = v else { return }
      let s = HKQuantitySample(type: HKQuantityType(id), quantity: HKQuantity(unit: unit, doubleValue: v),
                               start: date, end: date, metadata: metadata(provenance, source: source))
      store.save(s) { ok, e in self.done(ok, e) }
    }
    func save(_ id: HKQuantityTypeIdentifier, _ unit: HKUnit, _ v: Double?) {
      guard id == .bodyTemperature, Self.ExportPolicy.canWriteBodyTemperature(source: tempSource) else { return }
      save(id, unit, v, .confirmedStandard, tempSource)
    }
    if Self.ExportPolicy.canWriteHRV(source: hrvSource) {
      save(.heartRateVariabilitySDNN, .secondUnit(with: .milli), hrvSDNN, .confirmedStandard, hrvSource)
    }
    if Self.ExportPolicy.canWriteRestingHR(source: rhrSource) {
      save(.restingHeartRate, HKUnit.count().unitDivided(by: .minute()), rhr, .confirmedStandard, rhrSource)
    }
    if Self.ExportPolicy.canWriteRespiratoryRate(source: respSource) {
      save(.respiratoryRate, HKUnit.count().unitDivided(by: .minute()), resp, .derivedFormula, respSource)
    }
    save(.bodyTemperature, .degreeCelsius(), tempC)   // skin temp → bodyTemperature (apps can't WRITE appleSleepingWristTemperature)
    #endif
  }

  /// Per-minute energy expenditure → Apple Health's Move ring (active) + Resting Energy (basal). We are the sole
  /// energy source (no Apple Watch competing), so a single per-minute sample of each avoids double-counting.
  public func writeEnergy(active: Double, basal: Double, start: Date, end: Date, hrSource: String? = nil) {
    #if os(iOS)
    guard end > start else { return }
    var s: [HKSample] = []
    if active > 0, Self.ExportPolicy.canWriteActiveEnergy(hrSource: hrSource) {
      s.append(HKQuantitySample(type: HKQuantityType(.activeEnergyBurned),
        quantity: HKQuantity(unit: .kilocalorie(), doubleValue: active), start: start, end: end,
        metadata: metadata(.derivedFormula, source: hrSource)))
    }
    if basal > 0, hrSource != nil { s.append(HKQuantitySample(type: HKQuantityType(.basalEnergyBurned),
      quantity: HKQuantity(unit: .kilocalorie(), doubleValue: basal), start: start, end: end,
      metadata: metadata(.derivedFormula, source: "profile_bmr"))) }
    if !s.isEmpty { store.save(s) { ok, e in self.done(ok, e) } }
    #endif
  }

  /// Write the night's sleep stages to Apple Health (HealthKit sleepAnalysis). Segments are laid out back-to-back
  /// across [start,end] in duration order — the per-stage TOTALS match what Health aggregates per day. iOS 16+ stages.
  public func writeSleep(deepMin: Int, remMin: Int, lightMin: Int, awakeMin: Int, start: Date, end: Date) {
    #if os(iOS)
    guard end > start, deepMin + remMin + lightMin > 0 else { return }
    let type = HKCategoryType(.sleepAnalysis)
    var t = start
    func seg(_ minutes: Int, _ value: HKCategoryValueSleepAnalysis) {
      guard minutes > 0 else { return }
      let e = t.addingTimeInterval(Double(minutes) * 60)
      store.save(HKCategorySample(type: type, value: value.rawValue, start: t, end: e,
        metadata: metadata(.heuristicSleepStage, source: "local_sleep_staging"))) { ok, er in self.done(ok, er) }
      t = e
    }
    seg(deepMin, .asleepDeep); seg(remMin, .asleepREM); seg(lightMin, .asleepCore); seg(awakeMin, .awake)
    #endif
  }

  /// Periodic live heart-rate sample (called ~1×/min) — gives Apple Health a permanent HR record.
  public func writeHR(_ bpm: Int, source: String? = nil, date: Date = Date()) {
    #if os(iOS)
    guard bpm > 0, Self.ExportPolicy.canWriteHeartRate(source: source) else { return }
    let unit = HKUnit.count().unitDivided(by: .minute())
    store.save(HKQuantitySample(type: HKQuantityType(.heartRate), quantity: HKQuantity(unit: unit, doubleValue: Double(bpm)),
      start: date, end: date, metadata: metadata(.confirmedStandard, source: source))) { ok, e in self.done(ok, e) }
    #endif
  }
  /// A completed day's step total (written at midnight rollover for the day that just ended).
  public func writeDailySteps(_ steps: Int, start: Date, end: Date) {
    #if os(iOS)
    guard steps > 0, end > start else { return }
    store.save(HKQuantitySample(type: HKQuantityType(.stepCount), quantity: HKQuantity(unit: .count(), doubleValue: Double(steps)),
      start: start, end: end, metadata: metadata(.derivedFormula, source: "imu_step_counter"))) { ok, e in self.done(ok, e) }
    #endif
  }
  public func writeVO2max(_ v: Double, date: Date = Date()) {
    #if os(iOS)
    guard v > 0, Self.ExportPolicy.canWriteEstimatedVO2max else { return }
    let unit = HKUnit.literUnit(with: .milli).unitDivided(by: HKUnit.gramUnit(with: .kilo).unitMultiplied(by: .minute()))   // mL/(kg·min)
    store.save(HKQuantitySample(type: HKQuantityType(.vo2Max), quantity: HKQuantity(unit: unit, doubleValue: v),
      start: date, end: date, metadata: metadata(.derivedFormula, source: "uth_formula"))) { ok, e in self.done(ok, e) }
    #endif
  }
  public func writeBodyMass(_ kg: Double, date: Date = Date()) {
    #if os(iOS)
    guard kg > 0 else { return }
    store.save(HKQuantitySample(type: HKQuantityType(.bodyMass), quantity: HKQuantity(unit: .gramUnit(with: .kilo), doubleValue: kg),
      start: date, end: date, metadata: metadata(.userEntered, source: "manual_weight"))) { ok, e in self.done(ok, e) }
    #endif
  }

  #if os(iOS)
  static func hkActivity(_ t: String) -> HKWorkoutActivityType {
    switch t {
    case "Run": return .running; case "Walk": return .walking; case "Bike": return .cycling
    case "Strength": return .traditionalStrengthTraining; case "HIIT": return .highIntensityIntervalTraining
    case "Yoga": return .yoga; case "Swim": return .swimming; case "Cardio": return .mixedCardio
    default: return .other
    }
  }
  #endif

  /// Write a full HKWorkout (type + duration + energy + distance) so it appears in the Fitness/Health app. Heart
  /// rate auto-correlates from the per-minute HR samples we write, so no separate HR attach is needed. HKWorkoutBuilder
  /// is the modern (non-deprecated) path.
  public func writeWorkout(type: String, start: Date, end: Date, kcal: Double, distanceKm: Double) {
    #if os(iOS)
    guard end > start else { return }
    let config = HKWorkoutConfiguration()
    config.activityType = Self.hkActivity(type)
    let builder = HKWorkoutBuilder(healthStore: store, configuration: config, device: .local())
    builder.beginCollection(withStart: start) { ok, _ in
      guard ok else { return }
      var samples: [HKSample] = []
      // NOTE: no active-energy sample here — the all-day per-minute activeEnergyBurned samples cover the workout
      // window and Health correlates them (adding energy here too would double-count in the Move ring).
      if distanceKm > 0, [.running, .walking, .cycling].contains(config.activityType) {
        let id: HKQuantityTypeIdentifier = config.activityType == .cycling ? .distanceCycling : .distanceWalkingRunning
        samples.append(HKQuantitySample(type: HKQuantityType(id),
          quantity: HKQuantity(unit: .meter(), doubleValue: distanceKm * 1000), start: start, end: end))
      }
      let finish = { builder.endCollection(withEnd: end) { _, _ in builder.finishWorkout { w, e in self.done(w != nil, e) } } }
      if samples.isEmpty { finish() } else { builder.add(samples) { _, _ in finish() } }
    }
    #endif
  }
}

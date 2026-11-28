import Foundation
import WhoopCore

// Golden-vector exporter for SleepStaging. Deterministic synthetic inputs -> run the REAL Swift staging ->
// emit {input rows, expected output} as JSON. The Kotlin port must reproduce these exactly.
// Run: TZ=UTC swift run sleepgolden > sleepstaging.json   (TZ=UTC pins Calendar.current for circadian logic)

func j(_ v: Double?) -> Any { v == nil ? NSNull() : v! }
func j(_ v: Int?) -> Any { v == nil ? NSNull() : v! }
func j(_ v: String?) -> Any { v == nil ? NSNull() : v! }

func rowJSON(_ r: SleepSample) -> [String: Any] {
  ["ts": r.ts, "hr": j(r.hr), "hrv": j(r.hrv), "motion": r.motion, "resp": j(r.resp),
   "temp": j(r.temp), "spo2": j(r.spo2), "hrSource": j(r.hrSource), "hrvSource": j(r.hrvSource),
   "hrvQuality": j(r.hrvQuality)]
}

func resultJSON(_ s: SleepResult) -> [String: Any] {
  ["ok": s.ok, "tibH": s.tibH, "tstH": s.tstH, "eff": s.eff,
   "deep": s.deep, "rem": s.rem, "light": s.light, "wake": s.wake, "nEp": s.nEp,
   "rhr": j(s.rhr), "sleepHRV": j(s.sleepHRV), "sleepResp": j(s.sleepResp), "sleepScore": j(s.sleepScore),
   "rhrSource": j(s.rhrSource), "sleepHRVSource": j(s.sleepHRVSource), "sleepHRVQuality": j(s.sleepHRVQuality),
   "hypnogram": s.hypnogram, "hrTrack": s.hrTrack,
   "hypnoStartTs": j(s.hypnoStartTs), "hypnoEpochSec": s.hypnoEpochSec,
   "tstRefinedH": s.tstRefinedH, "effRefined": s.effRefined,
   "onsetTrimMin": s.onsetTrimMin, "wakeTrimMin": s.wakeTrimMin,
   "napLikely": s.napLikely, "partial": s.partial,
   "onsetTs": j(s.onsetTs), "wakeTs": j(s.wakeTs), "winStartTs": j(s.winStartTs), "winEndTs": j(s.winEndTs)]
}

// Deterministic night: still (motion 0) sleep with periodic movements; HR dips early (deep), rises late (REM).
func night(base: Double, minutes: Int, sources: Bool = false) -> [SleepSample] {
  var rows = [SleepSample]()
  for i in 0..<minutes {
    let pos = Double(i) / Double(minutes)
    let baseHR = pos < 0.33 ? 50.0 : (pos < 0.66 ? 55.0 : 61.0)
    let wiggle = Double((i * 37) % 7) - 3.0
    let hr = baseHR + wiggle * 0.4
    let hrv = 70.0 - (hr - 50.0) + Double((i * 13) % 5)
    let motion = (i % 45 == 0 && i > 0) ? 0.4 : 0.0           // a brief movement every 45 min
    let resp = 13.5 + (pos > 0.66 ? 1.2 : 0.0) + Double((i * 11) % 3) * 0.1
    let temp = 36.3 + pos * 0.25
    let src: String? = sources ? (i % 2 == 0 ? "ppg" : "rr") : nil
    rows.append(SleepSample(ts: base + Double(i) * 60.0, hr: hr, hrv: hrv, motion: motion,
                            resp: resp, temp: temp, hrSource: src, hrvSource: src,
                            hrvQuality: sources ? (50 + i % 50) : nil))
  }
  return rows
}

// A still daytime block (for the circadian napLikely path).
func daytimeBlock(base: Double, minutes: Int) -> [SleepSample] {
  var rows = [SleepSample]()
  for i in 0..<minutes {
    let hr = 52.0 + Double((i * 17) % 5) * 0.3
    let motion = (i % 50 == 0 && i > 0) ? 0.4 : 0.0
    rows.append(SleepSample(ts: base + Double(i) * 60.0, hr: hr, hrv: 65.0, motion: motion,
                            resp: 14.0, temp: 36.5))
  }
  return rows
}

// Base timestamps chosen under UTC: 1_700_000_000 = 2023-11-14 22:13:20 UTC (a night start).
let nightBase = 1_700_000_000.0
// A daytime base: 2023-11-14 12:13:20 UTC.
let dayBase = 1_700_000_000.0 - 10.0 * 3600.0

var stageCases = [[String: Any]]()

// 1) full night, 8 h, with sources (exercises mergedSource + full hypnogram)
let n1 = night(base: nightBase, minutes: 480, sources: true)
stageCases.append(["name": "full_night_8h", "wasoMergeMin": 10,
                   "rows": n1.map(rowJSON), "expected": resultJSON(SleepStaging.stage(n1))])

// 2) too short (<120 HR rows) -> fail
let n2 = night(base: nightBase, minutes: 100)
stageCases.append(["name": "too_short", "wasoMergeMin": 10,
                   "rows": n2.map(rowJSON), "expected": resultJSON(SleepStaging.stage(n2))])

// 3) night with a mid-stream DATA GAP then a short fragment (block selection + partial path)
var n3 = night(base: nightBase, minutes: 200)
n3 += night(base: nightBase + (200.0 + 30.0) * 60.0, minutes: 90)   // 30-min gap, then 90-min fragment
stageCases.append(["name": "night_with_gap", "wasoMergeMin": 60,
                   "rows": n3.map(rowJSON), "expected": resultJSON(SleepStaging.stage(n3, wasoMergeMin: 60))])

// 4) daytime block centered in the afternoon -> napLikely path
let n4 = daytimeBlock(base: dayBase, minutes: 180)
stageCases.append(["name": "daytime_block", "wasoMergeMin": 10,
                   "rows": n4.map(rowJSON), "expected": resultJSON(SleepStaging.stage(n4))])

// isSustainedWake cases
func sw(_ recent: [Double], _ floor: Double) -> [String: Any] {
  ["recentHR": recent, "floor": floor, "expected": SleepStaging.isSustainedWake(recentHR: recent, floor: floor)]
}
let sustainedCases: [[String: Any]] = [
  sw(Array(repeating: 70.0, count: 20), 55.0),                 // all elevated -> true
  sw(Array(repeating: 56.0, count: 20), 55.0),                 // near floor -> false
  sw([70, 70, 56, 56, 56, 56, 56, 56, 56, 56, 56, 56, 56, 56, 56], 55.0),  // brief stir -> false
  sw([70, 70, 70], 55.0),                                      // too short (<15) -> false
]

// recoveryIndex cases
func ri(_ hrs: [Double]) -> [String: Any] {
  let r = SleepStaging.recoveryIndex(hrs.map { SleepSample(ts: 0, hr: $0, hrv: nil, motion: 0, resp: nil, temp: nil) })
  return ["hr": hrs, "expected": r == nil ? NSNull() : ["h": r!.h, "score": r!.score]]
}
// clean settling: starts low and stays near floor
var settle = [Double]()
for i in 0..<120 { settle.append(i < 10 ? 70.0 : 50.0 + Double(i % 3)) }
let recoveryIndexCases: [[String: Any]] = [
  ri(settle),
  ri(Array(repeating: 60.0, count: 20)),                       // too short (<30) -> nil
]

let out: [String: Any] = [
  "tolerance": 1e-9,
  "tz": "UTC",
  "stage_cases": stageCases,
  "sustained_cases": sustainedCases,
  "recoveryindex_cases": recoveryIndexCases,
]

let data = try JSONSerialization.data(withJSONObject: out, options: [.prettyPrinted, .sortedKeys])
FileHandle.standardOutput.write(data)

import Foundation
import WhoopCore

// Build an AUTHENTIC PersistedState with SYNTHETIC (non-personal) data and encode it with the real Swift JSONEncoder.
// The Kotlin PersistedStateDoc round-trip golden tests against this genuine Swift-encoded JSON.
// Run: swift run stategolden > synthetic_state.json

var s = PersistedState()

// Non-default baselines (so n/mean/variance exercise typed access; values are arbitrary fake numbers).
for v in [50.0, 55, 48, 52, 60, 47, 53, 51] { s.hrvBaseline.update(v) }   // n = 8 → ready
for v in [60.0, 62, 58, 61] { s.rhrBaseline.update(v) }
s.restHRVBaseline.update(45); s.restHRVBaseline.update(48)

// A few scalar / dictionary fields with safe fake data (exercise String, Int, [String:Double]).
s.intakeLog["2026-06-19"] = 1850
s.intakeLog["2026-06-18"] = 2100
s.coachMemo = "synthetic test memo — not real data"
s.aiModel = "google/gemini-2.5-flash"
s.calorieGoal = 1
s.moveGoal = 500

let enc = JSONEncoder()
enc.outputFormatting = [.sortedKeys, .prettyPrinted]
let data = try enc.encode(s)
FileHandle.standardOutput.write(data)

package com.tata.whoop.core

import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.fail
import org.junit.Test

class SleepStagingGoldenTest {
    @Test
    fun stageCasesMatchGoldenVectors() {
        val fixture = goldenFixture("sleepstaging.json")
        requireOnlyKnownKeys(fixture, setOf("tolerance", "tz", "stage_cases", "sustained_cases", "recoveryindex_cases"), "fixture")
        assertEquals("fixture tz", "UTC", fixture.getString("tz"))
        val tolerance = fixture.getDouble("tolerance")
        val cases = fixture.getJSONArray("stage_cases")

        for (caseIndex in 0 until cases.length()) {
            val case = cases.getJSONObject(caseIndex)
            requireOnlyKnownKeys(case, setOf("name", "wasoMergeMin", "rows", "expected"), "stage_cases[$caseIndex]")
            val label = "${case.getString("name")}[$caseIndex]"
            val rows = parseRows(case.getJSONArray("rows"), label)
            val actual = SleepStaging.stage(rows, case.getInt("wasoMergeMin"))
            assertSleepResult(case.getJSONObject("expected"), actual, tolerance, label)
        }
    }

    @Test
    fun sustainedWakeCasesMatchGoldenVectors() {
        val fixture = goldenFixture("sleepstaging.json")
        val cases = fixture.getJSONArray("sustained_cases")

        for (caseIndex in 0 until cases.length()) {
            val case = cases.getJSONObject(caseIndex)
            requireOnlyKnownKeys(case, setOf("recentHR", "floor", "expected"), "sustained_cases[$caseIndex]")
            val actual = SleepStaging.isSustainedWake(
                recentHR = case.getJSONArray("recentHR").toDoubleList(),
                floor = case.getDouble("floor"),
            )
            assertEquals("sustained_cases[$caseIndex]", case.getBoolean("expected"), actual)
        }
    }

    @Test
    fun recoveryIndexCasesMatchGoldenVectors() {
        val fixture = goldenFixture("sleepstaging.json")
        val tolerance = fixture.getDouble("tolerance")
        val cases = fixture.getJSONArray("recoveryindex_cases")

        for (caseIndex in 0 until cases.length()) {
            val case = cases.getJSONObject(caseIndex)
            requireOnlyKnownKeys(case, setOf("hr", "expected"), "recoveryindex_cases[$caseIndex]")
            val rows = case.getJSONArray("hr").toDoubleList().mapIndexed { index, hr ->
                SleepSample(
                    ts = index.toDouble() * 60.0,
                    hr = hr,
                    hrv = null,
                    motion = 0.0,
                    resp = null,
                    temp = null,
                )
            }
            val actual = SleepStaging.recoveryIndex(rows)
            val label = "recoveryindex_cases[$caseIndex]"
            if (case.isNull("expected")) {
                assertNull(label, actual)
            } else {
                val expected = case.getJSONObject("expected")
                requireOnlyKnownKeys(expected, setOf("h", "score"), "$label expected")
                val value = requireNotNull(actual) { label }
                assertClose(expected.getDouble("h"), value.h, tolerance, "$label h")
                assertEquals("$label score", expected.getInt("score"), value.score)
            }
        }
    }

    private fun parseRows(rowsJson: JSONArray, label: String): List<SleepSample> =
        (0 until rowsJson.length()).map { rowIndex ->
            val row = rowsJson.getJSONObject(rowIndex)
            requireOnlyKnownKeys(
                row,
                setOf("ts", "hr", "hrv", "motion", "resp", "temp", "spo2", "hrSource", "hrvSource", "hrvQuality"),
                "$label rows[$rowIndex]",
            )
            SleepSample(
                ts = row.getDouble("ts"),
                hr = nullableDouble(row, "hr"),
                hrv = nullableDouble(row, "hrv"),
                motion = row.getDouble("motion"),
                resp = nullableDouble(row, "resp"),
                temp = nullableDouble(row, "temp"),
                spo2 = nullableDouble(row, "spo2"),
                hrSource = nullableString(row, "hrSource"),
                hrvSource = nullableString(row, "hrvSource"),
                hrvQuality = nullableInt(row, "hrvQuality"),
            )
        }

    private fun assertSleepResult(expected: JSONObject, actual: SleepResult, tolerance: Double, label: String) {
        requireOnlyKnownKeys(
            expected,
            setOf(
                "ok",
                "tibH",
                "tstH",
                "eff",
                "deep",
                "rem",
                "light",
                "wake",
                "nEp",
                "rhr",
                "sleepHRV",
                "sleepResp",
                "sleepScore",
                "rhrSource",
                "sleepHRVSource",
                "sleepHRVQuality",
                "hypnogram",
                "hrTrack",
                "hypnoStartTs",
                "hypnoEpochSec",
                "tstRefinedH",
                "effRefined",
                "onsetTrimMin",
                "wakeTrimMin",
                "napLikely",
                "partial",
                "onsetTs",
                "wakeTs",
                "winStartTs",
                "winEndTs",
            ),
            "$label expected",
        )

        assertEquals("$label ok", expected.getBoolean("ok"), actual.ok)
        assertEquals("$label napLikely", expected.getBoolean("napLikely"), actual.napLikely)
        assertEquals("$label partial", expected.getBoolean("partial"), actual.partial)
        assertEquals("$label eff", expected.getInt("eff"), actual.eff)
        assertEquals("$label deep", expected.getInt("deep"), actual.deep)
        assertEquals("$label rem", expected.getInt("rem"), actual.rem)
        assertEquals("$label light", expected.getInt("light"), actual.light)
        assertEquals("$label wake", expected.getInt("wake"), actual.wake)
        assertEquals("$label nEp", expected.getInt("nEp"), actual.nEp)
        assertEquals("$label effRefined", expected.getInt("effRefined"), actual.effRefined)
        assertEquals("$label onsetTrimMin", expected.getInt("onsetTrimMin"), actual.onsetTrimMin)
        assertEquals("$label wakeTrimMin", expected.getInt("wakeTrimMin"), actual.wakeTrimMin)
        assertClose(expected.getDouble("tibH"), actual.tibH, tolerance, "$label tibH")
        assertClose(expected.getDouble("tstH"), actual.tstH, tolerance, "$label tstH")
        assertClose(expected.getDouble("hypnoEpochSec"), actual.hypnoEpochSec, tolerance, "$label hypnoEpochSec")
        assertClose(expected.getDouble("tstRefinedH"), actual.tstRefinedH, tolerance, "$label tstRefinedH")
        assertNullableDouble(expected, "rhr", actual.rhr, tolerance, "$label rhr")
        assertNullableDouble(expected, "sleepHRV", actual.sleepHRV, tolerance, "$label sleepHRV")
        assertNullableDouble(expected, "sleepResp", actual.sleepResp, tolerance, "$label sleepResp")
        assertNullableDouble(expected, "sleepScore", actual.sleepScore, tolerance, "$label sleepScore")
        assertNullableDouble(expected, "hypnoStartTs", actual.hypnoStartTs, tolerance, "$label hypnoStartTs")
        assertNullableDouble(expected, "onsetTs", actual.onsetTs, tolerance, "$label onsetTs")
        assertNullableDouble(expected, "wakeTs", actual.wakeTs, tolerance, "$label wakeTs")
        assertNullableDouble(expected, "winStartTs", actual.winStartTs, tolerance, "$label winStartTs")
        assertNullableDouble(expected, "winEndTs", actual.winEndTs, tolerance, "$label winEndTs")
        assertNullableString(expected, "rhrSource", actual.rhrSource, "$label rhrSource")
        assertNullableString(expected, "sleepHRVSource", actual.sleepHRVSource, "$label sleepHRVSource")
        assertNullableInt(expected, "sleepHRVQuality", actual.sleepHRVQuality, "$label sleepHRVQuality")
        assertIntArray(expected.getJSONArray("hypnogram"), actual.hypnogram, "$label hypnogram")
        assertDoubleArray(expected.getJSONArray("hrTrack"), actual.hrTrack, tolerance, "$label hrTrack")
    }

    private fun assertIntArray(expected: JSONArray, actual: List<Int>, label: String) {
        assertEquals("$label size", expected.length(), actual.size)
        for (index in 0 until expected.length()) {
            assertEquals("$label[$index]", expected.getInt(index), actual[index])
        }
    }

    private fun assertDoubleArray(expected: JSONArray, actual: List<Double>, tolerance: Double, label: String) {
        assertEquals("$label size", expected.length(), actual.size)
        for (index in 0 until expected.length()) {
            assertClose(expected.getDouble(index), actual[index], tolerance, "$label[$index]")
        }
    }

    private fun assertNullableDouble(
        expected: JSONObject,
        key: String,
        actual: Double?,
        tolerance: Double,
        label: String,
    ) {
        if (expected.isNull(key)) {
            assertNull(label, actual)
        } else {
            assertClose(expected.getDouble(key), requireNotNull(actual) { label }, tolerance, label)
        }
    }

    private fun assertNullableString(expected: JSONObject, key: String, actual: String?, label: String) {
        if (expected.isNull(key)) {
            assertNull(label, actual)
        } else {
            assertEquals(label, expected.getString(key), actual)
        }
    }

    private fun assertNullableInt(expected: JSONObject, key: String, actual: Int?, label: String) {
        if (expected.isNull(key)) {
            assertNull(label, actual)
        } else {
            assertEquals(label, expected.getInt(key), actual)
        }
    }

    private fun nullableDouble(row: JSONObject, key: String): Double? =
        if (row.isNull(key)) null else row.getDouble(key)

    private fun nullableString(row: JSONObject, key: String): String? =
        if (row.isNull(key)) null else row.getString(key)

    private fun nullableInt(row: JSONObject, key: String): Int? =
        if (row.isNull(key)) null else row.getInt(key)

    private fun requireOnlyKnownKeys(json: JSONObject, allowed: Set<String>, label: String) {
        val keys = json.keys()
        while (keys.hasNext()) {
            val key = keys.next()
            if (key !in allowed) fail("$label unknown key $key")
        }
        for (key in allowed) {
            if (!json.has(key)) fail("$label missing key $key")
        }
    }
}

package com.tata.whoop.core

import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.fail
import org.junit.Test

class NapDetectorGoldenTest {
    @Test
    fun detectCasesMatchGoldenVectors() {
        val fixture = goldenFixture("napdetector.json")
        val tolerance = fixture.getDouble("tolerance")
        val cases = fixture.getJSONArray("detect_cases")

        for (caseIndex in 0 until cases.length()) {
            val case = cases.getJSONObject(caseIndex)
            val label = "${case.getString("name")}[$caseIndex]"
            val rows = parseRows(case.getJSONArray("rows"))
            val actual = detectFromParams(rows, case.getJSONObject("params"), label)
            val expected = case.getJSONArray("expected")

            assertEquals("$label nap count", expected.length(), actual.size)
            for (napIndex in 0 until expected.length()) {
                val expectedNap = expected.getJSONObject(napIndex)
                val actualNap = actual[napIndex]
                val napLabel = "$label nap[$napIndex]"

                assertClose(expectedNap.getDouble("start"), actualNap.start, tolerance, "$napLabel start")
                assertClose(expectedNap.getDouble("end"), actualNap.end, tolerance, "$napLabel end")
                assertEquals("$napLabel avgHR", expectedNap.getInt("avgHR"), actualNap.avgHR)
                assertEquals(
                    "$napLabel confidence",
                    NapConfidence.valueOf(expectedNap.getString("confidence")),
                    actualNap.confidence,
                )
                assertClose(
                    expectedNap.getDouble("hrVolatility"),
                    actualNap.hrVolatility,
                    tolerance,
                    "$napLabel hrVolatility",
                )
                assertEquals("$napLabel durationMin", expectedNap.getInt("durationMin"), actualNap.durationMin)
            }
        }
    }

    @Test
    fun volatilityCasesMatchGoldenVectors() {
        val fixture = goldenFixture("napdetector.json")
        val tolerance = fixture.getDouble("tolerance")
        val cases = fixture.getJSONArray("volatility_cases")

        for (caseIndex in 0 until cases.length()) {
            val case = cases.getJSONObject(caseIndex)
            val actual = NapDetector.hrVolatility(case.getJSONArray("hr").toDoubleList())
            assertClose(case.getDouble("expected"), actual, tolerance, "volatility_cases[$caseIndex]")
        }
    }

    private fun parseRows(rowsJson: JSONArray): List<HRRow> =
        (0 until rowsJson.length()).map { rowIndex ->
            val row = rowsJson.getJSONObject(rowIndex)
            HRRow(
                ts = row.getDouble("ts"),
                hr = row.getDouble("hr"),
                steps = row.getInt("steps"),
            )
        }

    private fun detectFromParams(rows: List<HRRow>, params: JSONObject, label: String): List<Nap> {
        requireOnlyKnownParams(params, label)
        if (!params.has("restHR")) fail("$label params.restHR is required")

        val restHR = params.getDouble("restHR")
        val minHRDrop = if (params.has("minHRDrop")) params.getDouble("minHRDrop") else null
        val maxHRVolatility = if (params.has("maxHRVolatility")) params.getDouble("maxHRVolatility") else null
        val exclude = if (params.has("exclude")) parseExclude(params.getJSONArray("exclude")) else null

        return when {
            minHRDrop != null && maxHRVolatility != null && exclude != null ->
                NapDetector.detect(
                    rows = rows,
                    restHR = restHR,
                    minHRDrop = minHRDrop,
                    maxHRVolatility = maxHRVolatility,
                    exclude = exclude,
                )
            minHRDrop != null && maxHRVolatility != null ->
                NapDetector.detect(
                    rows = rows,
                    restHR = restHR,
                    minHRDrop = minHRDrop,
                    maxHRVolatility = maxHRVolatility,
                )
            minHRDrop != null && exclude != null ->
                NapDetector.detect(
                    rows = rows,
                    restHR = restHR,
                    minHRDrop = minHRDrop,
                    exclude = exclude,
                )
            maxHRVolatility != null && exclude != null ->
                NapDetector.detect(
                    rows = rows,
                    restHR = restHR,
                    maxHRVolatility = maxHRVolatility,
                    exclude = exclude,
                )
            minHRDrop != null ->
                NapDetector.detect(rows = rows, restHR = restHR, minHRDrop = minHRDrop)
            maxHRVolatility != null ->
                NapDetector.detect(rows = rows, restHR = restHR, maxHRVolatility = maxHRVolatility)
            exclude != null ->
                NapDetector.detect(rows = rows, restHR = restHR, exclude = exclude)
            else ->
                NapDetector.detect(rows = rows, restHR = restHR)
        }
    }

    private fun requireOnlyKnownParams(params: JSONObject, label: String) {
        val allowed = setOf("restHR", "minHRDrop", "maxHRVolatility", "exclude")
        val keys = params.keys()
        while (keys.hasNext()) {
            val key = keys.next()
            if (key !in allowed) fail("$label unknown param $key")
        }
    }

    private fun parseExclude(excludeJson: JSONArray): List<Pair<Double, Double>> =
        (0 until excludeJson.length()).map { windowIndex ->
            val window = excludeJson.getJSONObject(windowIndex)
            if (!window.has("start") || !window.has("end")) {
                fail("exclude[$windowIndex] requires start and end")
            }
            Pair(window.getDouble("start"), window.getDouble("end"))
        }
}

package com.tata.whoop.core

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class HRVGoldenTest {
    @Test
    fun metricsCases() {
        val fixture = goldenFixture("hrv.json")
        val tolerance = fixture.optDouble("tolerance", 1e-9)
        val cases = fixture.getJSONArray("metrics_cases")

        for (caseIndex in 0 until cases.length()) {
            val case = cases.getJSONObject(caseIndex)
            val name = case.getString("name")
            val actual = HRV.metrics(case.getJSONArray("rr").toDoubleList())
            val expected = case.get("expected")

            when (expected) {
                JSONObject.NULL -> assertNull(name, actual)
                is JSONObject -> {
                    val metrics = requireNotNull(actual) { "$name expected metrics" }
                    assertClose(expected.getDouble("rmssd"), metrics.rmssd, tolerance, "$name rmssd")
                    assertClose(expected.getDouble("sdnn"), metrics.sdnn, tolerance, "$name sdnn")
                    assertClose(expected.getDouble("sd1"), metrics.sd1, tolerance, "$name sd1")
                    assertClose(expected.getDouble("sd2"), metrics.sd2, tolerance, "$name sd2")
                }
                else -> error("$name has unsupported expected shape: $expected")
            }
        }
    }

    @Test
    fun baevskyCases() {
        val fixture = goldenFixture("hrv.json")
        val cases = fixture.getJSONArray("baevsky_cases")

        for (caseIndex in 0 until cases.length()) {
            val case = cases.getJSONObject(caseIndex)
            val name = case.getString("name")
            val actual = HRV.baevskySI(case.getJSONArray("rr").toDoubleList())
            val expected = case.get("expected")

            when (expected) {
                JSONObject.NULL -> assertNull(name, actual)
                is Number -> assertEquals("$name stress index", expected.toInt(), actual)
                else -> error("$name has unsupported expected shape: $expected")
            }
        }
    }
}

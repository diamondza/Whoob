package com.tata.whoop.core

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class AFScreenGoldenTest {
    @Test
    fun afScreenMatchesGoldenVectors() {
        val fixture = goldenFixture("afscreen.json")
        val tolerance = fixture.getDouble("tolerance")
        val cases = fixture.getJSONArray("cases")

        for (index in 0 until cases.length()) {
            val case = cases.getJSONObject(index)
            val checksJson = case.getJSONArray("checks")
            val checks = (0 until checksJson.length()).map { checkIndex ->
                val check = checksJson.getJSONObject(checkIndex)
                AFCheck(
                    ts = check.getDouble("ts"),
                    isIrregular = check.getBoolean("isIrregular"),
                )
            }
            val outcome = AFScreen.evaluate(
                checks = checks,
                now = case.getDouble("now"),
            )
            val expected = case.getJSONObject("expected")
            val label = "${case.getString("name")}[$index]"

            assertEquals("$label status", AFStatus.valueOf(expected.getString("status")), outcome.status)
            assertEquals("$label recentIrregularCount", expected.getInt("recentIrregularCount"), outcome.recentIrregularCount)
            assertEquals("$label validChecksInWindow", expected.getInt("validChecksInWindow"), outcome.validChecksInWindow)
            if (expected.isNull("lastCheck")) {
                assertNull("$label lastCheck", outcome.lastCheck)
            } else {
                assertClose(
                    expected = expected.getDouble("lastCheck"),
                    actual = requireNotNull(outcome.lastCheck) { "$label lastCheck" },
                    tolerance = tolerance,
                    label = "$label lastCheck",
                )
            }
        }
    }
}

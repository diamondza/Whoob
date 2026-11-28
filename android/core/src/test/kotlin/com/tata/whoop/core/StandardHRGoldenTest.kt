package com.tata.whoop.core

import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class StandardHRGoldenTest {
    @Test
    fun parseGoldenCases() {
        val fixture = goldenFixture("standardhr.json")
        val tolerance = fixture.optDouble("tolerance", 1e-9)
        val cases = fixture.getJSONArray("cases")

        for (caseIndex in 0 until cases.length()) {
            val case = cases.getJSONObject(caseIndex)
            val name = case.getString("name")
            val bytes = case.getJSONArray("bytes").toByteArrayFixture()
            val actual = StandardHR.parse(bytes)
            val expected = case.get("expected")

            when (expected) {
                JSONObject.NULL -> assertNull(name, actual)
                is JSONObject -> {
                    val sample = requireNotNull(actual) { "$name expected a sample" }
                    assertEquals("$name hr", expected.getInt("hr"), sample.hr)
                    val rr = expected.getJSONArray("rr")
                    assertEquals("$name rr size", rr.length(), sample.rr.size)
                    for (index in 0 until rr.length()) {
                        assertClose(rr.getDouble(index), sample.rr[index], tolerance, "$name rr[$index]")
                    }
                }
                else -> error("$name has unsupported expected shape: $expected")
            }
        }
    }

    private fun JSONArray.toByteArrayFixture(): ByteArray =
        ByteArray(length()) { index -> (getInt(index) and 0xFF).toByte() }
}

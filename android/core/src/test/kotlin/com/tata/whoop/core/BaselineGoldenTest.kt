package com.tata.whoop.core

import org.junit.Test

class BaselineGoldenTest {
    @Test
    fun rollingBaselineMatchesGoldenVectors() {
        val fixture = goldenFixture("baseline.json")
        val tolerance = fixture.getDouble("tolerance")
        val cases = fixture.getJSONArray("cases")

        for (caseIndex in 0 until cases.length()) {
            val case = cases.getJSONObject(caseIndex)
            val baseline = RollingBaseline(alpha = case.getDouble("alpha"))
            val updates = case.getJSONArray("updates")
            val afterEach = case.optJSONArray("after_each")
            val name = case.getString("name")

            for (updateIndex in 0 until updates.length()) {
                baseline.update(updates.getDouble(updateIndex))
                if (afterEach != null) {
                    assertBaselineSnapshot(
                        expected = afterEach.getJSONObject(updateIndex),
                        actual = baseline,
                        tolerance = tolerance,
                        label = "$name after update ${updateIndex + 1}",
                    )
                }

                val queryKey = "z_query_at_n${baseline.n}"
                if (case.has(queryKey)) {
                    assertZQuery(case.getJSONObject(queryKey), baseline, tolerance, "$name $queryKey")
                }
            }

            if (case.has("final")) {
                assertBaselineSnapshot(
                    expected = case.getJSONObject("final"),
                    actual = baseline,
                    tolerance = tolerance,
                    label = "$name final",
                )
            }

            if (case.has("z_query")) {
                assertZQuery(case.getJSONObject("z_query"), baseline, tolerance, "$name z_query")
            }
        }
    }

    private fun assertZQuery(
        query: org.json.JSONObject,
        baseline: RollingBaseline,
        tolerance: Double,
        label: String,
    ) {
        assertNullableClose(
            expected = query.opt("z"),
            actual = baseline.z(query.getDouble("x")),
            tolerance = tolerance,
            label = label,
        )
    }
}

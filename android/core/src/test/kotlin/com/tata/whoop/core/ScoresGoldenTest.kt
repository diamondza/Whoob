package com.tata.whoop.core

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class ScoresGoldenTest {
    @Test
    fun scoresMatchGoldenVectors() {
        val fixture = goldenFixture("scores.json")
        val tolerance = fixture.getDouble("tolerance")
        val cases = fixture.getJSONArray("cases")

        for (index in 0 until cases.length()) {
            val case = cases.getJSONObject(index)
            val args = case.getJSONObject("args")
            val label = "${case.getString("fn")}[$index]"

            when (case.getString("fn")) {
                "phi" -> assertClose(
                    expected = case.getDouble("expected"),
                    actual = Scores.phi(args.getDouble("s")),
                    tolerance = tolerance,
                    label = label,
                )

                "recovery" -> assertClose(
                    expected = case.getDouble("expected"),
                    actual = Scores.recovery(
                        zHRV = args.getDouble("zHRV"),
                        zRHR = args.getDouble("zRHR"),
                        zRR = args.getDouble("zRR"),
                        zSleep = args.getDouble("zSleep"),
                    ),
                    tolerance = tolerance,
                    label = label,
                )

                "recovery_w" -> assertClose(
                    expected = case.getDouble("expected"),
                    actual = Scores.recovery(
                        zHRV = args.getDouble("zHRV"),
                        zRHR = args.getDouble("zRHR"),
                        zRR = args.getDouble("zRR"),
                        zSleep = args.getDouble("zSleep"),
                        weights = args.getJSONArray("weights").toDoubleArrayFixture(),
                    ),
                    tolerance = tolerance,
                    label = label,
                )

                "strain" -> assertClose(
                    expected = case.getDouble("expected"),
                    actual = Scores.strain(args.getDouble("trimp"), args.getDouble("tau")),
                    tolerance = tolerance,
                    label = label,
                )

                "calibrateTau" -> assertClose(
                    expected = case.getDouble("expected"),
                    actual = Scores.calibrateTau(
                        whoopStrain = args.getDouble("whoopStrain"),
                        trimp = args.getDouble("trimp"),
                    ),
                    tolerance = tolerance,
                    label = label,
                )

                "acwr" -> {
                    val actual = Scores.acwr(args.getDouble("acute"), args.getDouble("chronic"))
                    if (case.isNull("expected")) {
                        assertNull(label, actual)
                    } else {
                        assertClose(case.getDouble("expected"), requireNotNull(actual), tolerance, label)
                    }
                }

                "readiness" -> assertClose(
                    expected = case.getDouble("expected"),
                    actual = Scores.readiness(
                        recovery = args.getDouble("recovery"),
                        sleepScore = args.getDouble("sleepScore"),
                        tsbNorm = args.getDouble("tsbNorm"),
                        illnessPenalty = args.getDouble("illnessPenalty"),
                    ),
                    tolerance = tolerance,
                    label = label,
                )

                "performanceModel" -> assertPerformanceModel(case, args, tolerance, label)

                else -> error("Unhandled scores fn ${case.getString("fn")}")
            }
        }
    }

    private fun assertPerformanceModel(
        case: JSONObject,
        args: JSONObject,
        tolerance: Double,
        label: String,
    ) {
        val actual = Scores.performanceModel(args.getJSONArray("dailyLoads").toDoubleList())
        val expected = case.getJSONArray("expected")
        assertEquals("$label size", expected.length(), actual.size)
        for (index in 0 until expected.length()) {
            val expectedLoad = expected.getJSONObject(index)
            val actualLoad = actual[index]
            assertClose(expectedLoad.getDouble("ctl"), actualLoad.ctl, tolerance, "$label[$index] ctl")
            assertClose(expectedLoad.getDouble("atl"), actualLoad.atl, tolerance, "$label[$index] atl")
            assertClose(expectedLoad.getDouble("tsb"), actualLoad.tsb, tolerance, "$label[$index] tsb")
        }
    }
}

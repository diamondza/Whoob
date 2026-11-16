package com.tata.whoop.core

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Test

class PhysiologyGoldenTest {
    @Test
    fun physiologyMatchesGoldenVectors() {
        val fixture = goldenFixture("physiology.json")
        val tolerance = fixture.getDouble("tolerance")
        val cases = fixture.getJSONArray("cases")

        for (index in 0 until cases.length()) {
            val case = cases.getJSONObject(index)
            val args = case.getJSONObject("args")
            val label = "${case.getString("fn")}[$index]"

            when (case.getString("fn")) {
                "tanakaHRmax" -> assertClose(
                    expected = case.getDouble("expected"),
                    actual = Physiology.tanakaHRmax(args.getDouble("age")),
                    tolerance = tolerance,
                    label = label,
                )

                "karvonenHRR" -> assertClose(
                    expected = case.getDouble("expected"),
                    actual = Physiology.karvonenHRR(
                        hr = args.getDouble("hr"),
                        hrMax = args.getDouble("hrMax"),
                        hrRest = args.getDouble("hrRest"),
                    ),
                    tolerance = tolerance,
                    label = label,
                )

                "karvonenZone" -> assertEquals(
                    label,
                    case.getInt("expected"),
                    Physiology.karvonenZone(
                        hr = args.getDouble("hr"),
                        hrMax = args.getDouble("hrMax"),
                        hrRest = args.getDouble("hrRest"),
                    ),
                )

                "banisterTRIMP" -> assertClose(
                    expected = case.getDouble("expected"),
                    actual = Physiology.banisterTRIMP(
                        dtMin = args.getDouble("dtMin"),
                        hrr = args.getDouble("hrr"),
                        male = args.getBoolean("male"),
                    ),
                    tolerance = tolerance,
                    label = label,
                )

                "uthVO2max" -> assertClose(
                    expected = case.getDouble("expected"),
                    actual = Physiology.uthVO2max(
                        hrMax = args.getDouble("hrMax"),
                        hrRest = args.getDouble("hrRest"),
                    ),
                    tolerance = tolerance,
                    label = label,
                )

                "kcalPerMin" -> assertClose(
                    expected = case.getDouble("expected"),
                    actual = Physiology.kcalPerMin(
                        hr = args.getDouble("hr"),
                        weightKg = args.getDouble("weightKg"),
                        age = args.getDouble("age"),
                        male = args.getBoolean("male"),
                    ),
                    tolerance = tolerance,
                    label = label,
                )

                "mifflinBMR" -> assertClose(
                    expected = case.getDouble("expected"),
                    actual = Physiology.mifflinBMR(
                        weightKg = args.getDouble("weightKg"),
                        heightCm = args.getDouble("heightCm"),
                        age = args.getDouble("age"),
                        male = args.getBoolean("male"),
                    ),
                    tolerance = tolerance,
                    label = label,
                )

                "katchMcArdleBMR" -> assertClose(
                    expected = case.getDouble("expected"),
                    actual = Physiology.katchMcArdleBMR(
                        weightKg = args.getDouble("weightKg"),
                        bodyFatPct = args.getDouble("bodyFatPct"),
                    ),
                    tolerance = tolerance,
                    label = label,
                )

                "epocKcal" -> assertClose(
                    expected = case.getDouble("expected"),
                    actual = Physiology.epocKcal(
                        strain = args.getDouble("strain"),
                        activeKcal = args.getDouble("activeKcal"),
                    ),
                    tolerance = tolerance,
                    label = label,
                )

                "branchedKcalPerMin" -> assertClose(
                    expected = case.getDouble("expected"),
                    actual = Physiology.branchedKcalPerMin(
                        hr = args.getDouble("hr"),
                        accelG = if (args.isNull("accelG")) null else args.getDouble("accelG"),
                        weightKg = args.getDouble("weightKg"),
                        heightCm = args.getDouble("heightCm"),
                        age = args.getDouble("age"),
                        male = args.getBoolean("male"),
                        hrMax = args.getDouble("hrMax"),
                        hrRest = args.getDouble("hrRest"),
                    ),
                    tolerance = tolerance,
                    label = label,
                )

                "metKcal" -> assertClose(
                    expected = case.getDouble("expected"),
                    actual = Physiology.metKcal(
                        type = args.getString("type"),
                        weightKg = args.getDouble("weightKg"),
                        minutes = args.getDouble("minutes"),
                    ),
                    tolerance = tolerance,
                    label = label,
                )

                "reconcileSessionKcal" -> assertSessionKcal(
                    expected = case.getJSONObject("expected"),
                    actual = Physiology.reconcileSessionKcal(
                        hrKcal = args.getDouble("hrKcal"),
                        type = args.getString("type"),
                        weightKg = args.getDouble("weightKg"),
                        minutes = args.getDouble("minutes"),
                        avgHRR = args.getDouble("avgHRR"),
                    ),
                    tolerance = tolerance,
                    label = label,
                )

                "stepsKcal" -> assertClose(
                    expected = case.getDouble("expected"),
                    actual = Physiology.stepsKcal(
                        steps = args.getInt("steps"),
                        weightKg = args.getDouble("weightKg"),
                        heightCm = args.getDouble("heightCm"),
                    ),
                    tolerance = tolerance,
                    label = label,
                )

                "energyBalance" -> assertEnergyBalance(
                    expected = case.getJSONObject("expected"),
                    actual = EnergyBalance(
                        expended = args.getDouble("expended"),
                        intake = args.getDouble("intake"),
                        weightKg = args.getDouble("weightKg"),
                    ),
                    tolerance = tolerance,
                    label = label,
                )

                "recoveryHours" -> assertClose(
                    expected = case.getDouble("expected"),
                    actual = Physiology.recoveryHours(
                        strain = args.getDouble("strain"),
                        recovery = args.getDouble("recovery"),
                    ),
                    tolerance = tolerance,
                    label = label,
                )

                "trainingEffectAerobic" -> assertClose(
                    expected = case.getDouble("expected"),
                    actual = Physiology.trainingEffectAerobic(args.getJSONArray("zoneMin").toDoubleList()),
                    tolerance = tolerance,
                    label = label,
                )

                "trainingEffectAnaerobic" -> assertClose(
                    expected = case.getDouble("expected"),
                    actual = Physiology.trainingEffectAnaerobic(args.getJSONArray("zoneMin").toDoubleList()),
                    tolerance = tolerance,
                    label = label,
                )

                "autonomicBalance" -> assertAutonomicBalance(
                    expected = case.getJSONObject("expected"),
                    actual = Physiology.autonomicBalance(
                        sd1 = args.getDouble("sd1"),
                        sd2 = args.getDouble("sd2"),
                    ),
                    tolerance = tolerance,
                    label = label,
                )

                "fitnessAgeBreakdown" -> assertFitnessAgeBreakdown(
                    expected = case.getJSONObject("expected"),
                    actual = Physiology.fitnessAgeBreakdown(
                        vo2max = args.getDouble("vo2max"),
                        rhr = nullableDouble(args, "rhr"),
                        bodyFatPct = nullableDouble(args, "bodyFatPct"),
                        smi = nullableDouble(args, "smi"),
                        measured = args.getBoolean("measured"),
                        age = args.getDouble("age"),
                        male = args.getBoolean("male"),
                    ),
                    tolerance = tolerance,
                    label = label,
                )

                else -> error("unhandled fn ${case.getString("fn")}")
            }
        }
    }

    private fun nullableDouble(args: JSONObject, key: String): Double? =
        if (!args.has(key) || args.isNull(key)) null else args.getDouble(key)

    private fun assertSessionKcal(
        expected: JSONObject,
        actual: SessionKcal,
        tolerance: Double,
        label: String,
    ) {
        assertClose(expected.getDouble("kcal"), actual.kcal, tolerance, "$label kcal")
        assertEquals("$label method", expected.getString("method"), actual.method)
    }

    private fun assertEnergyBalance(
        expected: JSONObject,
        actual: EnergyBalance,
        tolerance: Double,
        label: String,
    ) {
        assertClose(expected.getDouble("balance"), actual.balance, tolerance, "$label balance")
        assertClose(expected.getDouble("kgPerWeek"), actual.kgPerWeek, tolerance, "$label kgPerWeek")
        assertClose(expected.getDouble("lbPerWeek"), actual.lbPerWeek, tolerance, "$label lbPerWeek")
        assertEquals("$label status", expected.getString("status"), actual.status)
    }

    private fun assertAutonomicBalance(
        expected: JSONObject,
        actual: AutonomicBalance,
        tolerance: Double,
        label: String,
    ) {
        assertClose(expected.getDouble("ratio"), actual.ratio, tolerance, "$label ratio")
        assertEquals("$label label", expected.getString("label"), actual.label)
    }

    private fun assertFitnessAgeBreakdown(
        expected: JSONObject,
        actual: FitnessAgeBreakdown,
        tolerance: Double,
        label: String,
    ) {
        assertClose(expected.getDouble("fitnessAge"), actual.fitnessAge, tolerance, "$label fitnessAge")
        assertClose(expected.getDouble("chronoAge"), actual.chronoAge, tolerance, "$label chronoAge")
        assertClose(expected.getDouble("vo2"), actual.vo2, tolerance, "$label vo2")
        assertClose(expected.getDouble("vo2BaselineAge"), actual.vo2BaselineAge, tolerance, "$label vo2BaselineAge")

        val expectedTerms = expected.getJSONArray("terms")
        assertEquals("$label terms size", expectedTerms.length(), actual.terms.size)
        for (index in 0 until expectedTerms.length()) {
            val expectedTerm = expectedTerms.getJSONObject(index)
            val actualTerm = actual.terms[index]
            assertEquals("$label terms[$index] key", expectedTerm.getString("key"), actualTerm.key)
            assertClose(
                expected = expectedTerm.getDouble("inputValue"),
                actual = actualTerm.inputValue,
                tolerance = tolerance,
                label = "$label terms[$index] inputValue",
            )
            assertClose(
                expected = expectedTerm.getDouble("deltaYears"),
                actual = actualTerm.deltaYears,
                tolerance = tolerance,
                label = "$label terms[$index] deltaYears",
            )
            assertEquals("$label terms[$index] measured", expectedTerm.getBoolean("measured"), actualTerm.measured)
        }
    }
}

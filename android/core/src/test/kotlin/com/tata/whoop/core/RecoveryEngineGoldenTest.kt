package com.tata.whoop.core

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Test
import kotlin.math.ln

class RecoveryEngineGoldenTest {
    @Test
    fun recoveryEngineMatchesGoldenVectors() {
        val fixture = goldenFixture("recovery_engine.json")
        val tolerance = fixture.getDouble("tolerance")
        val cases = fixture.getJSONArray("cases")
        val warmupNights = cases.getJSONObject(0).getJSONArray("nights")

        for (index in 0 until cases.length()) {
            val case = cases.getJSONObject(index)
            when (case.getString("name")) {
                "warmup_then_ready" -> assertWarmupThenReady(case, tolerance)
                "good_vs_bad" -> assertGoodVsBad(case, warmupNights, tolerance)
                "tuned_weights_sleep_only" -> assertTunedWeightsSleepOnly(case, tolerance)
                else -> error("Unhandled recovery case ${case.getString("name")}")
            }
        }
    }

    private fun assertWarmupThenReady(case: JSONObject, tolerance: Double) {
        val state = PilotState(recoveryWeights = case.getJSONArray("weights").toDoubleArrayFixture())
        val nights = case.getJSONArray("nights")
        val results = case.getJSONArray("results")

        for (index in 0 until nights.length()) {
            val actual = processNight(nights.getJSONObject(index), state)
            assertRecoveryResult(results.getJSONObject(index), actual, tolerance, "warmup_then_ready[$index]")
        }
    }

    private fun assertGoodVsBad(case: JSONObject, warmupNights: org.json.JSONArray, tolerance: Double) {
        val weights = case.getJSONArray("weights").toDoubleArrayFixture()

        val goodState = warmedState(weights, warmupNights)
        val goodResult = processNight(case.getJSONObject("good_night"), goodState)
        assertRecoveryResult(case.getJSONObject("good_result"), goodResult, tolerance, "good_vs_bad good")

        val badState = warmedState(weights, warmupNights)
        val badResult = processNight(case.getJSONObject("bad_night"), badState)
        assertRecoveryResult(case.getJSONObject("bad_result"), badResult, tolerance, "good_vs_bad bad")
    }

    private fun assertTunedWeightsSleepOnly(case: JSONObject, tolerance: Double) {
        val state = PilotState(recoveryWeights = case.getJSONArray("weights").toDoubleArrayFixture())
        for (index in 0..9) {
            state.hrvBaseline.update(ln(48.0 + index % 5))
            state.rhrBaseline.update(53.0 + index % 4)
            state.respBaseline.update(13.5 + (index % 2) * 0.5)
            state.sleepBaseline.update(78.0 + index % 5)
        }

        val actual = processNight(case.getJSONObject("night"), state)
        assertRecoveryResult(case.getJSONObject("result"), actual, tolerance, "tuned_weights_sleep_only")
    }

    private fun warmedState(weights: DoubleArray, warmupNights: org.json.JSONArray): PilotState {
        val state = PilotState(recoveryWeights = weights)
        for (index in 0 until 7) {
            processNight(warmupNights.getJSONObject(index), state)
        }
        return state
    }

    private fun processNight(night: JSONObject, state: PilotState): RecoveryResult =
        RecoveryEngine.process(
            hrv = night.getDouble("hrv"),
            rhr = night.getDouble("rhr"),
            resp = if (night.has("resp") && !night.isNull("resp")) night.getDouble("resp") else null,
            sleepScore = if (night.has("sleepScore") && !night.isNull("sleepScore")) night.getDouble("sleepScore") else null,
            state = state,
        )

    private fun assertRecoveryResult(
        expected: JSONObject,
        actual: RecoveryResult,
        tolerance: Double,
        label: String,
    ) {
        assertNullableClose(expected.opt("recovery"), actual.recovery, tolerance, "$label recovery")
        assertNullableClose(expected.opt("readiness"), actual.readiness, tolerance, "$label readiness")
        assertEquals("$label ready", expected.getBoolean("ready"), actual.ready)
        assertEquals("$label nights", expected.getInt("nights"), actual.nights)
    }
}

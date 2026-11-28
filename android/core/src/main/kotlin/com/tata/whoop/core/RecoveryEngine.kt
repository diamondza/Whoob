package com.tata.whoop.core

import kotlin.math.ln
import kotlin.math.max

data class RecoveryResult(
    val recovery: Double?,
    val readiness: Double?,
    val ready: Boolean,
    val nights: Int,
)

class PilotState(
    val recoveryWeights: DoubleArray = doubleArrayOf(0.55, 0.20, 0.10, 0.15),
) {
    val hrvBaseline = RollingBaseline(alpha = 0.25)
    val rhrBaseline = RollingBaseline(alpha = 0.25)
    val respBaseline = RollingBaseline(alpha = 0.25)
    val sleepBaseline = RollingBaseline(alpha = 0.25)
}

object RecoveryEngine {
    fun process(
        hrv: Double,
        rhr: Double,
        resp: Double?,
        sleepScore: Double?,
        tsbNorm: Double = 50.0,
        illnessPenalty: Double = 0.0,
        state: PilotState,
    ): RecoveryResult {
        val lnHRV = ln(max(hrv, 1.0))
        val zHRV = state.hrvBaseline.z(lnHRV)
        val zRHR = state.rhrBaseline.z(rhr)
        val zResp = resp?.let { state.respBaseline.z(it) }
        val zSleep = sleepScore?.let { state.sleepBaseline.z(it) }

        state.hrvBaseline.update(lnHRV)
        state.rhrBaseline.update(rhr)
        if (resp != null) {
            state.respBaseline.update(resp)
        }
        if (sleepScore != null) {
            state.sleepBaseline.update(sleepScore)
        }

        if (zHRV == null || zRHR == null) {
            return RecoveryResult(recovery = null, readiness = null, ready = false, nights = state.hrvBaseline.n)
        }

        val rec = Scores.recovery(
            zHRV = zHRV,
            zRHR = zRHR,
            zRR = zResp ?: 0.0,
            zSleep = zSleep ?: 0.0,
            weights = state.recoveryWeights,
        )
        val rdy = Scores.readiness(
            recovery = rec,
            sleepScore = sleepScore ?: rec,
            tsbNorm = tsbNorm,
            illnessPenalty = illnessPenalty,
        )
        return RecoveryResult(recovery = rec, readiness = rdy, ready = true, nights = state.hrvBaseline.n)
    }
}

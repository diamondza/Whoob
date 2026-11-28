package com.tata.whoop.core

import kotlin.math.abs
import kotlin.math.exp
import kotlin.math.ln
import kotlin.math.max
import kotlin.math.min

data class Load(
    val ctl: Double,
    val atl: Double,
    val tsb: Double,
)

object Scores {
    private val defaultRecoveryWeights = doubleArrayOf(0.55, 0.20, 0.10, 0.15)
    private const val ErFScale = 1.1283791670955126
    private const val SqrtTwo = 1.4142135623730951

    fun phi(s: Double): Double = 0.5 * (1.0 + erf(s / SqrtTwo))

    fun recovery(
        zHRV: Double,
        zRHR: Double,
        zRR: Double,
        zSleep: Double,
        weights: DoubleArray = defaultRecoveryWeights,
    ): Double {
        val w = if (weights.size >= 4) weights else defaultRecoveryWeights
        return 100.0 * phi(w[0] * zHRV - w[1] * zRHR - w[2] * zRR + w[3] * zSleep)
    }

    fun recovery(
        zHRV: Double,
        zRHR: Double,
        zRR: Double,
        zSleep: Double,
        weights: List<Double>,
    ): Double = recovery(zHRV, zRHR, zRR, zSleep, weights.toDoubleArray())

    fun strain(trimp: Double, tau: Double): Double = 21.0 * (1.0 - exp(-trimp / tau))

    fun strainTarget(recovery: Double): Double = min(20.0, max(6.0, 8.0 + recovery / 100.0 * 10.0))

    fun sleepNeedH(base: Double, dayStrain: Double, debtH: Double): Double =
        base + (dayStrain / 21.0) * 0.75 + min(debtH * 0.3, 1.5)

    fun calibrateTau(whoopStrain: Double, trimp: Double): Double =
        -trimp / ln(1.0 - whoopStrain / 21.0)

    fun performanceModel(
        dailyLoads: List<Double>,
        ctlTau: Double = 42.0,
        atlTau: Double = 7.0,
    ): List<Load> {
        val kc = exp(-1.0 / ctlTau)
        val ka = exp(-1.0 / atlTau)
        var ctl = 0.0
        var atl = 0.0
        return dailyLoads.map { load ->
            ctl = ctl * kc + load * (1.0 - kc)
            atl = atl * ka + load * (1.0 - ka)
            Load(ctl = ctl, atl = atl, tsb = ctl - atl)
        }
    }

    fun acwr(acute: Double, chronic: Double): Double? = if (chronic == 0.0) null else acute / chronic

    fun readiness(
        recovery: Double,
        sleepScore: Double,
        tsbNorm: Double,
        illnessPenalty: Double = 0.0,
    ): Double = (0.5 * recovery + 0.3 * sleepScore + 0.2 * tsbNorm - illnessPenalty).coerceIn(0.0, 100.0)

    private fun erf(x: Double): Double {
        if (x.isNaN()) return Double.NaN
        if (x == 0.0) return 0.0

        val sign = if (x < 0.0) -1.0 else 1.0
        val limit = abs(x)
        if (limit >= 6.0) return sign

        fun f(t: Double): Double = exp(-t * t)

        fun simpson(left: Double, right: Double): Double {
            val mid = (left + right) / 2.0
            return (right - left) / 6.0 * (f(left) + 4.0 * f(mid) + f(right))
        }

        fun adaptive(
            left: Double,
            right: Double,
            eps: Double,
            whole: Double,
            depth: Int,
        ): Double {
            val mid = (left + right) / 2.0
            val leftArea = simpson(left, mid)
            val rightArea = simpson(mid, right)
            val delta = leftArea + rightArea - whole
            if (depth <= 0 || abs(delta) <= 15.0 * eps) {
                return leftArea + rightArea + delta / 15.0
            }
            return adaptive(left, mid, eps / 2.0, leftArea, depth - 1) +
                adaptive(mid, right, eps / 2.0, rightArea, depth - 1)
        }

        val integral = adaptive(0.0, limit, 1e-14, simpson(0.0, limit), 40)
        return sign * ErFScale * integral
    }
}

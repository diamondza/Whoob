package com.tata.whoop.core

import kotlin.math.floor
import kotlin.math.max
import kotlin.math.sqrt

data class HRVMetrics(
    val rmssd: Double,
    val sdnn: Double,
    val sd1: Double,
    val sd2: Double,
)

object HRV {
    fun metrics(rr: List<Double>): HRVMetrics? {
        if (rr.size < 3) return null
        val diff = rr.zipWithNext { previous, next -> next - previous }
        val rmssd = sqrt(mean(diff.map { it * it }))
        val sdnn = popStd(rr)
        val sd1 = rmssd / sqrt(2.0)
        val sd2 = sqrt(max(0.0, 2.0 * sdnn * sdnn - sd1 * sd1))
        return HRVMetrics(rmssd = rmssd, sdnn = sdnn, sd1 = sd1, sd2 = sd2)
    }

    fun baevskySI(rr: List<Double>): Int? {
        if (rr.size < 20) return null
        val hist = HashMap<Double, Int>()
        var mode = 0.0
        var modeCount = 0

        for (x in rr) {
            val b = swiftRound(x / 50.0) * 50.0
            val c = (hist[b] ?: 0) + 1
            hist[b] = c
            if (c > modeCount) {
                modeCount = c
                mode = b
            }
        }

        val mo = mode / 1000.0
        val amo = 100.0 * modeCount / rr.size
        val vr = ((rr.maxOrNull() ?: 0.0) - (rr.minOrNull() ?: 0.0)) / 1000.0
        if (!(mo > 0.0 && vr > 0.0)) return null
        return floor(amo / (2.0 * vr * mo) + 0.5).toInt()
    }

    private fun swiftRound(value: Double): Double = floor(value + 0.5)

    private fun mean(x: List<Double>): Double =
        x.sum() / x.size

    private fun popStd(x: List<Double>): Double {
        val m = mean(x)
        return sqrt(mean(x.map { (it - m) * (it - m) }))
    }
}

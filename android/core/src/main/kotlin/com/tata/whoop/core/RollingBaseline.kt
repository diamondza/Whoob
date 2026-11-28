package com.tata.whoop.core

import kotlin.math.sqrt

class RollingBaseline(
    val alpha: Double = 0.25,
) {
    data class Snapshot(val alpha: Double, val n: Int, val mean: Double, val variance: Double)

    var n: Int = 0
        private set

    var mean: Double = 0.0
        private set

    var variance: Double = 0.0
        private set

    val sd: Double
        get() = sqrt(variance)

    val ready: Boolean
        get() = n >= 7

    fun update(x: Double) {
        n += 1
        if (n == 1) {
            mean = x
            variance = 0.0
            return
        }

        val d = x - mean
        mean += alpha * d
        variance = (1 - alpha) * (variance + alpha * d * d)
    }

    fun z(x: Double): Double? = if (ready && sd > 0.0) {
        (x - mean) / sd
    } else {
        null
    }

    fun snapshot(): Snapshot = Snapshot(alpha, n, mean, variance)

    companion object {
        fun fromSnapshot(s: Snapshot): RollingBaseline {
            val b = RollingBaseline(s.alpha)
            b.n = s.n
            b.mean = s.mean
            b.variance = s.variance
            return b
        }
    }
}

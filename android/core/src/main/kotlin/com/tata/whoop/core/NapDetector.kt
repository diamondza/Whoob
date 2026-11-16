package com.tata.whoop.core

import kotlin.math.floor
import kotlin.math.sqrt

enum class NapConfidence {
    high,
    low,
}

data class HRRow(
    val ts: Double,
    val hr: Double,
    val steps: Int,
)

data class Nap(
    val start: Double,
    val end: Double,
    val avgHR: Int,
    val confidence: NapConfidence,
    val hrVolatility: Double,
) {
    val durationMin: Int
        get() = maxOf(0, ((end - start) / 60.0).toInt())
}

object NapDetector {
    fun hrVolatility(hr: List<Double>, window: Int = 10): Double {
        val xs = hr.filter { it > 0.0 }
        if (xs.size < 2) return 0.0

        fun sd(values: List<Double>): Double {
            val mean = values.sum() / values.size.toDouble()
            return sqrt(values.sumOf { (it - mean) * (it - mean) } / values.size.toDouble())
        }

        if (xs.size <= window) return sd(xs)

        val sds = (0..(xs.size - window)).map { index ->
            sd(xs.subList(index, index + window))
        }
        return sds.sorted()[sds.size / 2]
    }

    fun detect(
        rows: List<HRRow>,
        restHR: Double,
        minMin: Int = 20,
        stillSteps: Int = 3,
        hrMargin: Double = 10.0,
        gapTol: Int = 3,
        minHRDrop: Double = 0.0,
        preWindowMin: Int = 12,
        maxHRVolatility: Double = 0.0,
        exclude: List<Pair<Double, Double>> = emptyList(),
    ): List<Nap> {
        val sortedRows = rows.sortedBy { it.ts }
        if (sortedRows.size < minMin) return emptyList()

        val quiet = BooleanArray(sortedRows.size)
        for (index in sortedRows.indices) {
            val stepDelta = if (index == 0) {
                0
            } else {
                maxOf(0, sortedRows[index].steps - sortedRows[index - 1].steps)
            }
            quiet[index] = sortedRows[index].hr > 0.0 &&
                stepDelta <= stillSteps &&
                sortedRows[index].hr <= restHR + hrMargin
        }

        val naps = mutableListOf<Nap>()
        var index = 0
        while (index < sortedRows.size) {
            if (!quiet[index]) {
                index += 1
                continue
            }

            var scan = index
            var lastQuiet = index
            var gap = 0
            while (scan + 1 < sortedRows.size) {
                scan += 1
                if (quiet[scan]) {
                    lastQuiet = scan
                    gap = 0
                } else {
                    gap += 1
                    if (gap > gapTol) break
                }
            }

            val start = sortedRows[index].ts
            val end = sortedRows[lastQuiet].ts + 60.0
            val overlapsExcludedWindow = exclude.any { window ->
                start < window.second && end > window.first
            }

            if (((end - start) / 60.0).toInt() >= minMin && !overlapsExcludedWindow) {
                val hrs = sortedRows.subList(index, lastQuiet + 1)
                    .map { it.hr }
                    .filter { it > 0.0 }
                val runAvg = if (hrs.isEmpty()) 0.0 else hrs.sum() / hrs.size.toDouble()
                var keep = true
                var confidence = NapConfidence.high
                var volatility = 0.0

                if (minHRDrop > 0.0 || maxHRVolatility > 0.0) {
                    var droppedEnough = true
                    if (minHRDrop > 0.0) {
                        val preStart = maxOf(0, index - preWindowMin)
                        val preHRs = sortedRows.subList(preStart, index)
                            .map { it.hr }
                            .filter { it > 0.0 }
                        val preAvg = if (preHRs.isEmpty()) null else preHRs.sum() / preHRs.size.toDouble()
                        droppedEnough = preAvg?.let { runAvg <= it - minHRDrop } ?: true
                    }

                    val clearlyAsleep = runAvg > 0.0 && runAvg <= restHR + 3.0
                    var stable = true
                    var volOK = true
                    if (maxHRVolatility > 0.0) {
                        volatility = hrVolatility(hrs)
                        stable = volatility <= maxHRVolatility
                        volOK = volatility <= maxHRVolatility * 2.0
                    }

                    keep = (droppedEnough || clearlyAsleep) && volOK
                    confidence = if (droppedEnough && stable) NapConfidence.high else NapConfidence.low
                }

                if (keep) {
                    naps.add(
                        Nap(
                            start = start,
                            end = end,
                            avgHR = floor(runAvg + 0.5).toInt(),
                            confidence = confidence,
                            hrVolatility = volatility,
                        ),
                    )
                }
            }

            index = lastQuiet + 1
        }

        return naps
    }
}

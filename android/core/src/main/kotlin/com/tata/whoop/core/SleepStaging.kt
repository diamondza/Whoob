package com.tata.whoop.core

import java.time.Instant
import java.time.ZoneOffset
import kotlin.math.floor
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sqrt

data class SleepSample(
    val ts: Double,
    val hr: Double?,
    val hrv: Double?,
    val motion: Double,
    val resp: Double?,
    val temp: Double?,
    val spo2: Double? = null,
    val hrSource: String? = null,
    val hrvSource: String? = null,
    val hrvQuality: Int? = null,
)

data class SleepResult(
    val ok: Boolean,
    val tibH: Double,
    val tstH: Double,
    val eff: Int,
    val deep: Int,
    val rem: Int,
    val light: Int,
    val wake: Int,
    val nEp: Int,
    val rhr: Double?,
    val sleepHRV: Double?,
    val sleepResp: Double?,
    val sleepScore: Double?,
    val rhrSource: String?,
    val sleepHRVSource: String?,
    val sleepHRVQuality: Int?,
    val hypnogram: List<Int>,
    val hrTrack: List<Double> = emptyList(),
    val hypnoStartTs: Double? = null,
    val hypnoEpochSec: Double = 60.0,
    val tstRefinedH: Double,
    val effRefined: Int,
    val onsetTrimMin: Int,
    val wakeTrimMin: Int,
    val napLikely: Boolean,
    val partial: Boolean = false,
    val onsetTs: Double? = null,
    val wakeTs: Double? = null,
    val winStartTs: Double? = null,
    val winEndTs: Double? = null,
)

data class RecoveryIndex(val h: Double, val score: Int)

object SleepStaging {
    fun mean(a: List<Double>): Double = if (a.isEmpty()) 0.0 else a.sum() / a.size.toDouble()

    fun std(a: List<Double>): Double {
        if (a.isEmpty()) return 1.0
        val m = mean(a)
        val v = sqrt(a.sumOf { (it - m) * (it - m) } / a.size.toDouble())
        return if (v == 0.0) 1.0 else v
    }

    fun mergedSource(raw: List<String?>): String? {
        val sources = raw.filterNotNull().filter { it.isNotEmpty() }
        if (sources.isEmpty()) return null
        val uniq = sources.toSet()
        if (uniq.size == 1) return sources[0]
        if (uniq.any { it.contains("candidate") }) return "mixed_candidate"
        if (uniq.contains("rr") && uniq.contains("ppg")) return "mixed_rr_ppg"
        return "mixed"
    }

    internal data class Epoch(
        val ts: Double,
        val hr: Double?,
        val hrv: Double?,
        val mot: Double,
        val resp: Double?,
        val temp: Double?,
        val hrSource: String?,
        val hrvSource: String?,
        val hrvQuality: Int?,
    )

    internal data class MainBlock(val si: Int, val ei: Int, val partial: Boolean)

    internal fun mainBlock(ep: List<Epoch>, sleepFlag: List<Int>, wasoMergeMin: Int = 10): MainBlock? {
        val gapBreak = 15.0 * 60.0
        val blocks = mutableListOf<Pair<Int, Int>>()
        var cur: Pair<Int, Int>? = null
        var gap = 0

        for (i in sleepFlag.indices) {
            if (i > 0 && ep[i].ts - ep[i - 1].ts > gapBreak && cur != null) {
                blocks.add(cur)
                cur = null
                gap = 0
            }
            if (sleepFlag[i] == 1) {
                cur = if (cur == null) Pair(i, i) else Pair(cur.first, i)
                gap = 0
            } else if (cur != null) {
                gap += 1
                if (gap > wasoMergeMin) {
                    blocks.add(cur)
                    cur = null
                }
            }
        }
        if (cur != null) blocks.add(cur)
        if (blocks.isEmpty()) return null

        fun isNight(b: Pair<Int, Int>): Boolean {
            if (b.second - b.first + 1 < 60) return false
            val h = utcHour(ep[(b.first + b.second) / 2].ts)
            return h >= 20 || h < 11
        }

        val nightBlocks = blocks.filter(::isNight)
        val pool = nightBlocks.ifEmpty { blocks }
        val main = pool.reduce { acc, b ->
            if (b.second - b.first > acc.second - acc.first) b else acc
        }
        val si = main.first
        val ei = main.second

        var endIdx = ei
        while (true) {
            var b = endIdx
            while (b > si && sleepFlag[b] == 1) b -= 1
            if (b <= si) break
            val trailBout = endIdx - b
            var w = b
            while (w > si && sleepFlag[w] == 0) w -= 1
            val wakeGap = b - w
            val sleepBefore = w - si
            if (w > si && wakeGap >= 4 && sleepBefore >= 180 && trailBout.toDouble() < 0.5 * sleepBefore.toDouble()) {
                endIdx = w
            } else {
                break
            }
        }

        val precededByGap = si > 0 && ep[si].ts - ep[si - 1].ts > gapBreak
        val followedByGap = ei < ep.size - 1 && ep[ei + 1].ts - ep[ei].ts > gapBreak
        val partial = (precededByGap || followedByGap) && (endIdx - si + 1) < 5 * 60
        return MainBlock(si, endIdx, partial)
    }

    fun stage(rows: List<SleepSample>, wasoMergeMin: Int = 10): SleepResult {
        val fail = SleepResult(
            ok = false,
            tibH = 0.0,
            tstH = 0.0,
            eff = 0,
            deep = 0,
            rem = 0,
            light = 0,
            wake = 0,
            nEp = 0,
            rhr = null,
            sleepHRV = null,
            sleepResp = null,
            sleepScore = null,
            rhrSource = null,
            sleepHRVSource = null,
            sleepHRVQuality = null,
            hypnogram = emptyList(),
            tstRefinedH = 0.0,
            effRefined = 0,
            onsetTrimMin = 0,
            wakeTrimMin = 0,
            napLikely = false,
        )
        if (rows.count { it.hr != null } < 120) return fail
        val epSec = 60.0

        val ep = mutableListOf<Epoch>()
        var bk: Long? = null
        var bhr = mutableListOf<Double>()
        var bhrv = mutableListOf<Double>()
        var bmot = 0.0
        var bresp = mutableListOf<Double>()
        var btemp = mutableListOf<Double>()
        var bhrSrc = mutableListOf<String?>()
        var bhrvSrc = mutableListOf<String?>()
        var bhrvQ = mutableListOf<Int>()

        fun flush() {
            ep.add(
                Epoch(
                    ts = requireNotNull(bk).toDouble() * epSec,
                    hr = if (bhr.isEmpty()) null else mean(bhr),
                    hrv = if (bhrv.isEmpty()) null else mean(bhrv),
                    mot = bmot,
                    resp = if (bresp.isEmpty()) null else mean(bresp),
                    temp = if (btemp.isEmpty()) null else mean(btemp),
                    hrSource = mergedSource(bhrSrc),
                    hrvSource = mergedSource(bhrvSrc),
                    hrvQuality = if (bhrvQ.isEmpty()) {
                        null
                    } else {
                        swiftRoundedNonNegative(bhrvQ.sum().toDouble() / bhrvQ.size.toDouble())
                    },
                ),
            )
        }

        for (r in rows) {
            val k = floor(r.ts / epSec).toLong()
            if (bk == null || bk != k) {
                if (bk != null) flush()
                bk = k
                bhr = mutableListOf()
                bhrv = mutableListOf()
                bmot = 0.0
                bresp = mutableListOf()
                btemp = mutableListOf()
                bhrSrc = mutableListOf()
                bhrvSrc = mutableListOf()
                bhrvQ = mutableListOf()
            }
            if (r.hr != null) {
                bhr.add(r.hr)
                bhrSrc.add(r.hrSource)
            }
            if (r.hrv != null) {
                bhrv.add(r.hrv)
                bhrvSrc.add(r.hrvSource)
                if (r.hrvQuality != null) bhrvQ.add(r.hrvQuality)
            }
            bmot = max(bmot, r.motion)
            if (r.resp != null) bresp.add(r.resp)
            if (r.temp != null) btemp.add(r.temp)
        }
        if (bk != null) flush()
        if (ep.size < 60) return fail

        val w = listOf(106.0, 54.0, 58.0, 76.0, 230.0, 74.0, 67.0)
        val mot = ep.map { it.mot }
        val sm = mot.sorted()
        val hiRaw = sm[floor(sm.size.toDouble() * 0.9).toInt()]
        val hi = if (hiRaw > 0.0) hiRaw else 0.05
        val sc = if (hi > 0.0) 20.0 / hi else 400.0

        fun ck(i: Int): Double {
            var s = 0.0
            for (k in -4..2) {
                val j = i + k
                if (j < 0 || j >= mot.size) continue
                s += w[k + 4] * mot[j] * sc
            }
            return 0.0001 * s
        }

        val sleepFlag = ep.indices.map { if (ck(it) < 1.0) 1 else 0 }
        val mb = mainBlock(ep, sleepFlag, wasoMergeMin) ?: return fail
        val si = mb.si
        val ei = mb.ei
        val win = ep.subList(si, ei + 1)
        if (win.size < 60) return fail

        val isWake = mutableListOf<Boolean>()
        for (i in win.indices) {
            val activityWake = ck(si + i) >= 1.0
            val motionWake = win[i].mot > hi * 0.6
            val missingHR = win[i].hr == null
            isWake.add(activityWake || motionWake || missingHR)
        }
        val sIdx = win.indices.filter { !isWake[it] }
        if (sIdx.isEmpty()) return fail

        fun sub(key: (Epoch) -> Double?): List<Double> = sIdx.mapNotNull { key(win[it]) }
        val shr = sub { it.hr }
        val mHR = mean(shr)
        val sdHR = std(shr)
        val shrv = sub { it.hrv }
        val mHRV = if (shrv.isEmpty()) null else mean(shrv)
        val sdHRV = if (shrv.isEmpty()) 1.0 else std(shrv)
        val tmps = sub { it.temp }.sorted()
        val medTemp = if (tmps.isEmpty()) null else tmps[tmps.size / 2]
        val rrv = mutableMapOf<Int, Double>()
        for (i in sIdx) {
            val wn = mutableListOf<Double>()
            for (k in -2..2) {
                val j = i + k
                if (j >= 0 && j < win.size && win[j].resp != null) wn.add(requireNotNull(win[j].resp))
            }
            if (wn.size >= 3) rrv[i] = std(wn)
        }
        val rv = sIdx.mapNotNull { rrv[it] }
        val mRRV = if (rv.isEmpty()) null else mean(rv)
        val sdRRV = if (rv.isEmpty()) 1.0 else std(rv)
        val resps = sub { it.resp }
        val mResp = if (resps.isEmpty()) null else mean(resps)
        val sdResp = if (resps.isEmpty()) 1.0 else std(resps)

        val fDeep = mutableMapOf<Int, Double>()
        val fRem = mutableMapOf<Int, Double>()
        val n = win.size.toDouble()
        for (i in sIdx) {
            val e = win[i]
            val pos = i.toDouble() / n
            val mins = i
            val zhr = (requireNotNull(e.hr) - mHR) / sdHR
            val zhrv = if (mHRV != null && e.hrv != null && e.hrv != 0.0) (e.hrv - mHRV) / sdHRV else 0.0
            val zrrv = if (mRRV != null && rrv[i] != null) (requireNotNull(rrv[i]) - mRRV) / sdRRV else 0.0
            val zresp = if (mResp != null && e.resp != null) (e.resp - mResp) / sdResp else 0.0
            val td = if (medTemp != null && e.temp != null) e.temp - medTemp else 0.0
            val motPen = e.mot / if (hi == 0.0) 1.0 else hi
            val earlyBias = if (pos < 0.4) 0.6 else if (pos > 0.6) -0.6 else 0.0
            val lateBias = if (pos > 0.55) 0.6 else if (pos < 0.35) -0.6 else 0.0
            val deepScore = -zhr + 0.3 * zhrv - 0.4 * zrrv - 0.3 * zresp
            fDeep[i] = deepScore + 0.5 * td - motPen + earlyBias
            val remScore = zhr - 0.3 * zhrv + 0.4 * zrrv + 0.2 * zresp - motPen + lateBias
            fRem[i] = if (mins < 70) -1e9 else remScore
        }

        val nS = sIdx.size
        val remN = swiftRoundedNonNegative(0.26 * nS.toDouble())
        val deepN = swiftRoundedNonNegative(0.22 * nS.toDouble())
        val remSet = sIdx.sortedWith(compareByDescending<Int> { fRem.getValue(it) })
            .take(remN)
            .filter { fRem.getValue(it) > -1e8 }
            .toSet()
        val deepSet = sIdx.filter { it !in remSet }
            .sortedWith(compareByDescending<Int> { fDeep.getValue(it) })
            .take(deepN)
            .toSet()

        val stages = win.indices.map { i ->
            when {
                isWake[i] -> "Wake"
                i in remSet -> "REM"
                i in deepSet -> "Deep"
                else -> "Light"
            }
        }

        fun mode3(arr: List<String>, i: Int): String {
            val lo = max(0, i - 1)
            val hi2 = min(arr.size, i + 2)
            val counts = mutableMapOf<String, Int>()
            val order = mutableListOf<String>()
            for (x in arr.subList(lo, hi2)) {
                if (counts[x] == null) order.add(x)
                counts[x] = counts.getOrDefault(x, 0) + 1
            }
            var best = order[0]
            for (q in order) {
                if (counts.getValue(q) > counts.getValue(best)) best = q
            }
            return best
        }

        val sm3 = stages.indices.map { mode3(stages, it) }.toMutableList()
        repeat(2) {
            for (i in 1 until sm3.size - 1) {
                if (sm3[i] != sm3[i - 1] && sm3[i - 1] == sm3[i + 1]) sm3[i] = sm3[i - 1]
            }
        }

        fun cnt(s: String): Int = sm3.count { it == s }
        val asleep = sm3.count { it != "Wake" }

        fun code(s: String): Int = if (s == "Deep") 0 else if (s == "Light") 1 else if (s == "REM") 2 else 3
        val step = max(1, (sm3.size + 119) / 120)
        val hypno = sm3.indices.step(step).map { code(sm3[it]) }
        val hypnoStartTs = win.firstOrNull()?.ts
        val hypnoEpochSec = step.toDouble() * epSec
        val hrRaw = sm3.indices.step(step).map { win[it].hr }
        val hrTrack = MutableList(hrRaw.size) { 0.0 }
        var carryHR = hrRaw.filterNotNull().firstOrNull() ?: 0.0
        for (i in hrRaw.indices) {
            if (hrRaw[i] != null) carryHR = requireNotNull(hrRaw[i])
            hrTrack[i] = carryHR
        }

        var rhr: Double? = null
        var rhrSource: String? = null
        val hrPairs = sIdx.mapNotNull { i ->
            val h = win[i].hr
            if (h == null) null else Pair(h, win[i].hrSource)
        }
        if (hrPairs.size >= 5) {
            var lo = Double.POSITIVE_INFINITY
            var loSources = listOf<String?>()
            for (i in 0..(hrPairs.size - 5)) {
                val slice = hrPairs.subList(i, i + 5)
                val avg = slice.sumOf { it.first } / 5.0
                if (avg < lo) {
                    lo = avg
                    loSources = slice.map { it.second }
                }
            }
            rhr = lo
            rhrSource = mergedSource(loSources)
        }

        val deepHRVEpochs = win.indices.filter { sm3[it] == "Deep" && win[it].hrv != null }
        val deepHRV = deepHRVEpochs.mapNotNull { win[it].hrv }
        val sleepHRV = if (deepHRV.isNotEmpty()) mean(deepHRV) else if (shrv.isEmpty()) null else mHRV
        val sleepHRVSource = if (deepHRV.isNotEmpty()) {
            mergedSource(deepHRVEpochs.map { win[it].hrvSource })
        } else {
            mergedSource(sIdx.mapNotNull { if (win[it].hrv == null) null else win[it].hrvSource })
        }
        val sleepHRVQualityEpochs = if (deepHRV.isNotEmpty()) deepHRVEpochs else sIdx
        val qs = sleepHRVQualityEpochs.mapNotNull { if (win[it].hrv == null) null else win[it].hrvQuality }
        val sleepHRVQuality = if (qs.isEmpty()) null else swiftRoundedNonNegative(qs.sum().toDouble() / qs.size.toDouble())
        val sresp = sub { it.resp }
        val sleepResp = if (sresp.isEmpty()) null else mean(sresp)
        val tst = asleep.toDouble() / 60.0
        val need = 8.0
        val durC = min(1.0, tst / need)
        val effC = asleep.toDouble() / win.size.toDouble()
        val stageC = min(1.0, (cnt("Deep") + cnt("REM")).toDouble() / (0.40 * max(asleep, 1).toDouble()))
        val sleepScoreComposite = 0.55 * durC + 0.25 * effC + 0.20 * stageC
        val sleepScore = 100.0 * sleepScoreComposite

        val refinedAwake = MutableList(win.size) { false }
        val asleepHRs = win.indices.filter { sm3[it] != "Wake" }.mapNotNull { win[it].hr }
        if (asleepHRs.size >= 5) {
            var floor = Double.POSITIVE_INFINITY
            for (i in 0..(asleepHRs.size - 5)) {
                floor = min(floor, asleepHRs.subList(i, i + 5).sum() / 5.0)
            }
            val meanA = mean(asleepHRs)
            val thr = floor + max(8.0, 0.5 * max(0.0, meanA - floor))
            for (i in win.indices) {
                if (sm3[i] == "Wake") {
                    refinedAwake[i] = true
                    continue
                }
                val h = win[i].hr ?: continue
                val hrvHigh = if (mHRV != null && win[i].hrv != null) requireNotNull(win[i].hrv) > mHRV else false
                if (h > thr && !hrvHigh) refinedAwake[i] = true
            }
        }

        fun runStart(): Int {
            for (i in win.indices) {
                if (!refinedAwake[i]) {
                    if (i + 2 < win.size && !refinedAwake[i + 1] && !refinedAwake[i + 2]) return i
                }
            }
            return 0
        }

        val rOn = runStart()
        val rWake = win.indices.lastOrNull { !refinedAwake[it] } ?: (win.size - 1)
        val refinedAsleep = (rOn..max(rOn, rWake)).count { !refinedAwake[it] }
        val tstRefined = refinedAsleep.toDouble() / 60.0
        val effRef = if (win.isNotEmpty()) {
            swiftRoundedNonNegative(refinedAsleep.toDouble() / win.size.toDouble() * 100.0)
        } else {
            0
        }
        val midHour = utcHour(win[win.size / 2].ts)
        val napLikely = midHour in 10..20 && tst < 4.0

        val tibH = (ei - si + 1).toDouble() / 60.0
        val effPct = swiftRoundedNonNegative(asleep.toDouble() / win.size.toDouble() * 100.0)
        val wakeTrim = max(0, win.size - 1 - rWake)
        val onsetIdx = min(rOn, win.size - 1)
        val wakeIdx = max(0, min(rWake, win.size - 1))
        val onsetTsOut = win[onsetIdx].ts
        val wakeTsOut = win[wakeIdx].ts

        return SleepResult(
            ok = true,
            tibH = tibH,
            tstH = tst,
            eff = effPct,
            deep = cnt("Deep"),
            rem = cnt("REM"),
            light = cnt("Light"),
            wake = cnt("Wake"),
            nEp = win.size,
            rhr = rhr,
            sleepHRV = sleepHRV,
            sleepResp = sleepResp,
            sleepScore = sleepScore,
            rhrSource = rhrSource,
            sleepHRVSource = sleepHRVSource,
            sleepHRVQuality = sleepHRVQuality,
            hypnogram = hypno,
            hrTrack = hrTrack,
            hypnoStartTs = hypnoStartTs,
            hypnoEpochSec = hypnoEpochSec,
            tstRefinedH = tstRefined,
            effRefined = effRef,
            onsetTrimMin = rOn,
            wakeTrimMin = wakeTrim,
            napLikely = napLikely,
            partial = mb.partial,
            onsetTs = onsetTsOut,
            wakeTs = wakeTsOut,
            winStartTs = win.firstOrNull()?.ts,
            winEndTs = win.lastOrNull()?.ts,
        )
    }

    fun isSustainedWake(recentHR: List<Double>, floor: Double, fracThreshold: Double = 0.8): Boolean {
        if (recentHR.size < 15) return false
        val elevated = recentHR.count { it >= floor + 8.0 }
        return elevated.toDouble() / recentHR.size.toDouble() >= fracThreshold
    }

    fun recoveryIndex(rows: List<SleepSample>): RecoveryIndex? {
        val hr = rows.mapNotNull { it.hr }
        if (hr.size < 30) return null
        val sorted = hr.sorted()
        val trough = sorted[max(0, sorted.size / 20)]
        val win = 15
        for (i in 0 until (hr.size - win)) {
            if (hr[i] <= trough + 5.0) {
                val window = hr.subList(i, min(hr.size, i + win))
                val within = window.count { it <= trough + 8.0 }
                if (within.toDouble() / window.size.toDouble() >= 0.75) {
                    val hours = i.toDouble() / 60.0
                    val totalH = hr.size.toDouble() / 60.0
                    val score = max(0.0, min(100.0, 100.0 * (1.0 - hours / max(totalH, 1.0)))).toInt()
                    return RecoveryIndex(hours, score)
                }
            }
        }
        return null
    }

    private fun swiftRoundedNonNegative(value: Double): Int = floor(value + 0.5).toInt()

    private fun utcHour(ts: Double): Int =
        Instant.ofEpochSecond(ts.toLong()).atZone(ZoneOffset.UTC).hour
}

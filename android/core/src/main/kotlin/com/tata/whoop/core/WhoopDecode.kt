package com.tata.whoop.core

import kotlin.math.abs
import kotlin.math.sqrt

sealed class WhoopRecord {
    data class RealtimeHR(val hr: Int) : WhoopRecord()
    data class K18(val tempC: Double, val hr: Int, val resp: Int, val ts: Long) : WhoopRecord()
    data class Imu(
        val nc: Int,
        val ax0: Double,
        val ay0: Double,
        val az0: Double,
        val gyroCount: Int,
        val gx0: Int,
    ) : WhoopRecord()
    data class Optical(val samples: List<Long>) : WhoopRecord()
    data class DataRange(val head: Long, val watermark: Long) : WhoopRecord()
    data class Other(val pt: Int, val k: Int, val len: Int) : WhoopRecord()
}

object WhoopDecode {
    const val accScale = 4096.0

    private fun u8(f: ByteArray, off: Int): Int = f[8 + off].toInt() and 0xFF

    private fun u16le(f: ByteArray, off: Int): Int =
        u8(f, off) or (u8(f, off + 1) shl 8)

    private fun i16le(f: ByteArray, off: Int): Int {
        val v = u16le(f, off)
        return if (v >= 0x8000) v - 0x10000 else v
    }

    private fun u32le(f: ByteArray, off: Int): Long =
        (
            u8(f, off).toLong() or
                (u8(f, off + 1).toLong() shl 8) or
                (u8(f, off + 2).toLong() shl 16) or
                (u8(f, off + 3).toLong() shl 24)
            ) and 0xFFFFFFFFL

    fun decode(f: ByteArray): WhoopRecord? {
        if (f.size < 9) return null
        val len = f.size - 8
        val pt = u8(f, 0)
        val k = u8(f, 1)
        if (pt == 40) {
            if (len < 9) return null
            return WhoopRecord.RealtimeHR(hr = u8(f, 8))
        }
        if (pt == 47 && k == 18 && len >= 67) {
            val temp = i16le(f, 65) / 100.0
            return WhoopRecord.K18(tempC = temp, hr = u8(f, 14), resp = u8(f, 35), ts = u32le(f, 7))
        }
        if (pt == 43 && k == 21 && len >= 620) {
            var nc = u16le(f, 14)
            if (nc > 100) nc = 100
            var gc = 0
            var gx = 0
            if (len >= 1236) {
                gc = u16le(f, 622)
                if (gc > 100) gc = 100
                gx = i16le(f, 632)
            }
            return WhoopRecord.Imu(
                nc = nc,
                ax0 = i16le(f, 20) / accScale,
                ay0 = i16le(f, 220) / accScale,
                az0 = i16le(f, 420) / accScale,
                gyroCount = gc,
                gx0 = gx,
            )
        }
        if ((pt == 43 || pt == 47) && k == 20 && len == 2132) {
            return WhoopRecord.Optical(samples = (0 until 25).map { u32le(f, 239 + 4 * it) })
        }
        if (pt == 36 && len >= 22) {
            return WhoopRecord.DataRange(head = u32le(f, 14), watermark = u32le(f, 18))
        }
        return WhoopRecord.Other(pt = pt, k = k, len = len)
    }

    fun imuPeakMag(f: ByteArray): Double = imuBatch(f).first

    fun imuBatch(f: ByteArray): Pair<Double, Double> {
        val len = f.size - 8
        if (f.size < 9 || u8(f, 0) != 43 || u8(f, 1) != 21 || len < 620) return Pair(0.0, 0.0)
        var nc = u16le(f, 14)
        if (nc > 100) nc = 100
        if (nc < 1) return Pair(0.0, 0.0)

        var peak = 0.0
        var sum = 0.0
        for (i in 0 until nc) {
            val ax = i16le(f, 20 + 2 * i) / accScale
            val ay = i16le(f, 220 + 2 * i) / accScale
            val az = i16le(f, 420 + 2 * i) / accScale
            val m = abs(sqrt(ax * ax + ay * ay + az * az) - 1)
            if (m > peak) peak = m
            sum += m
        }
        return Pair(peak, sum / nc)
    }
}

class Accum {
    private val buf = ArrayList<Byte>()

    fun feed(chunk: ByteArray): List<ByteArray> {
        buf.addAll(chunk.toList())
        val out = ArrayList<ByteArray>()
        while (true) {
            val start = buf.indexOfFirst { (it.toInt() and 0xFF) == 0xAA }
            if (start < 0) {
                buf.clear()
                break
            }
            if (start > 0) {
                buf.subList(0, start).clear()
            }
            if (buf.size < 8) break
            if ((buf[1].toInt() and 0xFF) != 0x01) {
                buf.removeAt(0)
                continue
            }
            val declared = (buf[2].toInt() and 0xFF) or ((buf[3].toInt() and 0xFF) shl 8)
            val flen = declared + 8
            if (flen > maxFrameLen) {
                buf.removeAt(0)
                continue
            }
            if (buf.size < flen) break
            out.add(buf.subList(0, flen).toByteArray())
            buf.subList(0, flen).clear()
        }
        return out
    }

    private companion object {
        const val maxFrameLen = 8192
    }
}

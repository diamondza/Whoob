package com.tata.whoop.core

object StandardHR {
    data class Sample(val hr: Int, val rr: List<Double>)

    fun parse(d: ByteArray): Sample? {
        if (d.size < 2) return null
        val flags = u8(d, 0)
        val hr16 = (flags and 0x01) != 0
        val hr = if (hr16) {
            if (d.size < 3) return null
            u8(d, 1) or (u8(d, 2) shl 8)
        } else {
            u8(d, 1)
        }

        var i = if (hr16) 3 else 2
        if ((flags and 0x08) != 0) i += 2

        val rr = ArrayList<Double>()
        while (i + 1 < d.size) {
            val ms = (u8(d, i) or (u8(d, i + 1) shl 8)) / 1024.0 * 1000.0
            if (ms > 300.0 && ms < 2000.0) {
                rr.add(ms)
            }
            i += 2
        }
        return Sample(hr = hr, rr = rr)
    }

    private fun u8(d: ByteArray, index: Int): Int = d[index].toInt() and 0xFF
}

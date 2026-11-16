package com.tata.whoop.core

object WhoopFrame {
    private val crc32Table: LongArray = LongArray(256) { n ->
        var c = n.toLong()
        repeat(8) {
            c = if ((c and 1L) != 0L) {
                0xEDB88320L xor (c ushr 1)
            } else {
                c ushr 1
            }
        }
        c and 0xFFFFFFFFL
    }

    fun crc16modbus(d: ByteArray): Int {
        var c = 0xFFFF
        for (byte in d) {
            c = c xor (byte.toInt() and 0xFF)
            repeat(8) {
                c = if ((c and 1) != 0) {
                    (c ushr 1) xor 0xA001
                } else {
                    c ushr 1
                }
            }
        }
        return c and 0xFFFF
    }

    fun crc32(d: ByteArray): Long {
        var c = 0xFFFFFFFFL
        for (byte in d) {
            val index = ((c xor (byte.toInt() and 0xFF).toLong()) and 0xFFL).toInt()
            c = crc32Table[index] xor (c ushr 8)
        }
        return (c xor 0xFFFFFFFFL) and 0xFFFFFFFFL
    }

    fun build(seq: Int, cmd: Int, data: ByteArray): ByteArray {
        val payload = ArrayList<Byte>(3 + data.size + 7)
        payload.add(35.toByte())
        payload.add((seq and 0xFF).toByte())
        payload.add((cmd and 0xFF).toByte())
        data.forEach { payload.add(it) }
        while (payload.size % 4 != 0) {
            payload.add(0)
        }

        val cr = crc32(payload.toByteArray())
        val payloadWithCrc = ArrayList<Byte>(payload.size + 4)
        payloadWithCrc.addAll(payload)
        payloadWithCrc.add((cr and 0xFFL).toByte())
        payloadWithCrc.add(((cr ushr 8) and 0xFFL).toByte())
        payloadWithCrc.add(((cr ushr 16) and 0xFFL).toByte())
        payloadWithCrc.add(((cr ushr 24) and 0xFFL).toByte())

        val declaredLen = payloadWithCrc.size
        val header = ArrayList<Byte>(8)
        header.add(0xAA.toByte())
        header.add(0x01.toByte())
        header.add((declaredLen and 0xFF).toByte())
        header.add(((declaredLen ushr 8) and 0xFF).toByte())
        header.add(0x00.toByte())
        header.add(0x01.toByte())
        val hc = crc16modbus(header.toByteArray())
        header.add((hc and 0xFF).toByte())
        header.add(((hc ushr 8) and 0xFF).toByte())

        return (header + payloadWithCrc).toByteArray()
    }

    fun hex(b: ByteArray): String =
        b.joinToString(separator = "") { "%02x".format(it.toInt() and 0xFF) }

    fun bytes(hex: String): ByteArray {
        val out = ArrayList<Byte>(hex.length / 2)
        var index = 0
        while (index < hex.length) {
            val end = (index + 2).coerceAtMost(hex.length)
            val value = hex.substring(index, end).toIntOrNull(16) ?: 0
            out.add((value and 0xFF).toByte())
            index += 2
        }
        return out.toByteArray()
    }
}

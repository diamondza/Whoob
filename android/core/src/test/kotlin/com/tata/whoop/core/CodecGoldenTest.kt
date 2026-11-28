package com.tata.whoop.core

import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class CodecGoldenTest {
    @Test
    fun buildCasesMatchGoldenVectors() {
        val cases = goldenFixture("codec.json").getJSONArray("build_cases")

        for (index in 0 until cases.length()) {
            val case = cases.getJSONObject(index)
            val data = case.getJSONArray("data").toByteArray()
            val actual = WhoopFrame.hex(
                WhoopFrame.build(
                    seq = case.getInt("seq"),
                    cmd = case.getInt("cmd"),
                    data = data,
                ),
            )
            assertEquals("${case.optString("name", "build")}[$index]", case.getString("hex"), actual)
        }
    }

    @Test
    fun crcCasesMatchGoldenVectors() {
        val cases = goldenFixture("codec.json").getJSONArray("crc_cases")

        for (index in 0 until cases.length()) {
            val case = cases.getJSONObject(index)
            val input = case.getJSONArray("input").toByteArray()
            val label = "${case.getString("name")}[$index]"

            assertEquals("$label crc16modbus", case.getLong("crc16modbus"), WhoopFrame.crc16modbus(input).toLong())
            assertEquals("$label crc32", case.getLong("crc32"), WhoopFrame.crc32(input))
        }
    }

    @Test
    fun decodeCasesMatchGoldenVectors() {
        val fixture = goldenFixture("codec.json")
        val tolerance = fixture.optDouble("tolerance", 1e-9)
        val cases = fixture.getJSONArray("decode_cases")

        for (index in 0 until cases.length()) {
            val case = cases.getJSONObject(index)
            val f = WhoopFrame.bytes(case.getString("hex"))
            val rec = WhoopDecode.decode(f)
            val expected = case.getJSONObject("expected")
            val label = "${case.getString("name")}[$index]"

            when (val kind = expected.getString("kind")) {
                "nil" -> assertNull("$label record", rec)
                "realtimeHR" -> {
                    assertTrue("$label record", rec is WhoopRecord.RealtimeHR)
                    val actual = rec as WhoopRecord.RealtimeHR
                    assertEquals("$label hr", expected.getInt("hr"), actual.hr)
                }
                "k18" -> {
                    assertTrue("$label record", rec is WhoopRecord.K18)
                    val actual = rec as WhoopRecord.K18
                    val tol = expected.optDouble("tolerance", tolerance)
                    assertClose(expected.getDouble("tempC"), actual.tempC, tol, "$label tempC")
                    assertEquals("$label hr", expected.getInt("hr"), actual.hr)
                    assertEquals("$label resp", expected.getInt("resp"), actual.resp)
                    assertEquals("$label ts", expected.getLong("ts"), actual.ts)
                }
                "imu" -> {
                    assertTrue("$label record", rec is WhoopRecord.Imu)
                    val actual = rec as WhoopRecord.Imu
                    assertEquals("$label nc", expected.getInt("nc"), actual.nc)
                    assertClose(expected.getDouble("ax0"), actual.ax0, tolerance, "$label ax0")
                    assertClose(expected.getDouble("ay0"), actual.ay0, tolerance, "$label ay0")
                    assertClose(expected.getDouble("az0"), actual.az0, tolerance, "$label az0")
                    assertEquals("$label gyroCount", expected.getInt("gyroCount"), actual.gyroCount)
                    assertEquals("$label gx0", expected.getInt("gx0"), actual.gx0)
                }
                "optical" -> {
                    assertTrue("$label record", rec is WhoopRecord.Optical)
                    val actual = rec as WhoopRecord.Optical
                    val samples = expected.getJSONArray("samples")
                    assertEquals("$label samples size", 25, actual.samples.size)
                    assertEquals("$label expected samples size", 25, samples.length())
                    for (sampleIndex in 0 until samples.length()) {
                        assertEquals(
                            "$label samples[$sampleIndex]",
                            samples.getLong(sampleIndex),
                            actual.samples[sampleIndex],
                        )
                    }
                }
                "dataRange" -> {
                    assertTrue("$label record", rec is WhoopRecord.DataRange)
                    val actual = rec as WhoopRecord.DataRange
                    assertEquals("$label head", expected.getLong("head"), actual.head)
                    assertEquals("$label watermark", expected.getLong("watermark"), actual.watermark)
                }
                "other" -> {
                    assertTrue("$label record", rec is WhoopRecord.Other)
                    val actual = rec as WhoopRecord.Other
                    assertEquals("$label pt", expected.getInt("pt"), actual.pt)
                    assertEquals("$label k", expected.getInt("k"), actual.k)
                    assertEquals("$label len", expected.getInt("len"), actual.len)
                }
                else -> error("unknown decode kind $kind")
            }

            if (case.has("imuBatch")) {
                assertNotNull("$label record", rec)
                val imuBatch = case.getJSONObject("imuBatch")
                val actual = WhoopDecode.imuBatch(f)
                assertClose(imuBatch.getDouble("peak"), actual.first, tolerance, "$label imuBatch peak")
                assertClose(imuBatch.getDouble("mean"), actual.second, tolerance, "$label imuBatch mean")
                assertClose(imuBatch.getDouble("peakMag"), WhoopDecode.imuPeakMag(f), tolerance, "$label imuPeakMag")
            }
        }
    }

    @Test
    fun accumCasesMatchGoldenVectors() {
        val cases = goldenFixture("codec.json").getJSONArray("accum_cases")

        for (index in 0 until cases.length()) {
            val case = cases.getJSONObject(index)
            val accum = Accum()
            val frames = ArrayList<String>()
            val chunks = case.getJSONArray("chunks")
            for (chunkIndex in 0 until chunks.length()) {
                val emitted = accum.feed(WhoopFrame.bytes(chunks.getString(chunkIndex)))
                frames.addAll(emitted.map { WhoopFrame.hex(it) })
            }

            val expected = case.getJSONArray("expected")
            val label = "${case.getString("name")}[$index]"
            assertEquals("$label emitted count", expected.length(), frames.size)
            for (frameIndex in 0 until expected.length()) {
                assertEquals("$label emitted[$frameIndex]", expected.getString(frameIndex), frames[frameIndex])
            }
        }
    }

    private fun JSONArray.toByteArray(): ByteArray =
        ByteArray(length()) { index -> (getInt(index) and 0xFF).toByte() }
}

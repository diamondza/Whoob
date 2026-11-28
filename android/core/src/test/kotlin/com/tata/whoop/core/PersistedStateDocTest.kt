package com.tata.whoop.core

import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.nio.file.Files
import java.nio.file.Path
import kotlin.math.abs

class PersistedStateDocTest {
    private val raw: String
        get() = Files.readString(Path.of("..", "fixtures", "golden", "synthetic_state.json"))

    @Test
    fun losslessRoundTrip() {
        val original = JSONObject(raw)
        val round = JSONObject(PersistedStateDoc.parse(raw).toJson())

        assertTrue(jsonSemanticEquals(original, round))
    }

    @Test
    fun readsTypedBaselines() {
        val original = JSONObject(raw)
        val doc = PersistedStateDoc.parse(raw)

        baselineKeys.filter { original.has(it) }.forEach { key ->
            val expected = original.getJSONObject(key)
            val actual = requireNotNull(doc.baseline(key)) { "$key baseline" }.snapshot()

            assertClose(expected.getDouble("alpha"), actual.alpha, 1e-9, "$key alpha")
            assertEquals("$key n", expected.getInt("n"), actual.n)
            assertClose(expected.getDouble("mean"), actual.mean, 1e-9, "$key mean")
            assertClose(expected.getDouble("variance"), actual.variance, 1e-9, "$key variance")
        }
        assertNull(doc.baseline("nope"))
    }

    @Test
    fun mutatesOneBaselineAndPreservesEverythingElse() {
        val original = JSONObject(raw)
        val doc = PersistedStateDoc.parse(raw)
        val snap = requireNotNull(doc.baseline("hrvBaseline")).snapshot()
        val modified = RollingBaseline.fromSnapshot(snap.copy(mean = snap.mean + 1.0, n = snap.n + 1))

        doc.setBaseline("hrvBaseline", modified)
        val round = JSONObject(doc.toJson())
        val updated = round.getJSONObject("hrvBaseline")

        assertClose(modified.alpha, updated.getDouble("alpha"), 1e-9, "hrvBaseline alpha")
        assertEquals("hrvBaseline n", modified.n, updated.getInt("n"))
        assertClose(modified.mean, updated.getDouble("mean"), 1e-9, "hrvBaseline mean")
        assertClose(modified.variance, updated.getDouble("variance"), 1e-9, "hrvBaseline variance")

        val keys = original.keys()
        while (keys.hasNext()) {
            val key = keys.next()
            if (key != "hrvBaseline") {
                assertTrue(key, jsonSemanticEquals(original.get(key), round.get(key)))
            }
        }
    }

    @Test
    fun readsAndWritesStringFields() {
        val doc = PersistedStateDoc.parse(raw)

        assertEquals("", doc.getString("restBaselineDate"))
        assertNull(doc.getString("nope"))

        doc.setString("restBaselineDate", "2026-06-19")

        assertEquals("2026-06-19", doc.getString("restBaselineDate"))
        assertEquals("2026-06-19", JSONObject(doc.toJson()).getString("restBaselineDate"))
    }

    private fun jsonSemanticEquals(a: Any?, b: Any?, tol: Double = 1e-9): Boolean {
        if (isNullish(a) && isNullish(b)) return true

        return when {
            a is JSONObject && b is JSONObject -> {
                val aKeys = a.keySet()
                val bKeys = b.keySet()
                aKeys == bKeys && aKeys.all { key -> jsonSemanticEquals(a.get(key), b.get(key), tol) }
            }
            a is JSONArray && b is JSONArray -> {
                a.length() == b.length() &&
                    (0 until a.length()).all { index -> jsonSemanticEquals(a.get(index), b.get(index), tol) }
            }
            a is Number && b is Number -> abs(a.toDouble() - b.toDouble()) <= tol
            a is String && b is String -> a == b
            a is Boolean && b is Boolean -> a == b
            else -> a == b
        }
    }

    private fun isNullish(value: Any?): Boolean = value == null || value == JSONObject.NULL

    private companion object {
        val baselineKeys = listOf(
            "hrvBaseline",
            "rhrBaseline",
            "respBaseline",
            "sleepBaseline",
            "tempBaseline",
            "restHRBaseline",
            "restHRVBaseline",
            "restTempBaseline",
        )
    }
}

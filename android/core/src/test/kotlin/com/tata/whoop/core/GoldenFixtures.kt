package com.tata.whoop.core

import org.json.JSONArray
import org.json.JSONObject
import java.nio.file.Files
import java.nio.file.Path
import kotlin.math.abs
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue

internal fun goldenFixture(name: String): JSONObject {
    val path = Path.of("..", "fixtures", "golden", name)
    return JSONObject(Files.readString(path))
}

internal fun JSONArray.toDoubleList(): List<Double> =
    (0 until length()).map { index -> getDouble(index) }

internal fun JSONArray.toDoubleArrayFixture(): DoubleArray =
    DoubleArray(length()) { index -> getDouble(index) }

internal fun assertClose(expected: Double, actual: Double, tolerance: Double, label: String) {
    assertTrue("$label expected <$expected> but was <$actual>", abs(actual - expected) <= tolerance)
}

internal fun assertNullableClose(expected: Any?, actual: Double?, tolerance: Double, label: String) {
    if (expected == null || expected == JSONObject.NULL) {
        assertNull(label, actual)
    } else {
        assertClose((expected as Number).toDouble(), requireNotNull(actual) { label }, tolerance, label)
    }
}

internal fun assertBaselineSnapshot(
    expected: JSONObject,
    actual: RollingBaseline,
    tolerance: Double,
    label: String,
) {
    assertEquals("$label n", expected.getInt("n"), actual.n)
    assertClose(expected.getDouble("mean"), actual.mean, tolerance, "$label mean")
    assertClose(expected.getDouble("variance"), actual.variance, tolerance, "$label variance")
    assertClose(expected.getDouble("sd"), actual.sd, tolerance, "$label sd")
    assertEquals("$label ready", expected.getBoolean("ready"), actual.ready)
}

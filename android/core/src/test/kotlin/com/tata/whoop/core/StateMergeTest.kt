package com.tata.whoop.core

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Test

class StateMergeTest {
    private val docA = PersistedStateDoc.parse(
        """
        {
          "hrvBaseline":{"alpha":0.25,"n":8,"mean":51.7,"variance":12.5},
          "coachMemo":"A",
          "restBaselineDate":"2026-06-18"
        }
        """.trimIndent(),
    )

    private val docB = PersistedStateDoc.parse(
        """
        {
          "hrvBaseline":{"alpha":0.25,"n":12,"mean":54.1,"variance":10.0},
          "coachMemo":"B",
          "restBaselineDate":"2026-06-19",
          "moveGoal":600
        }
        """.trimIndent(),
    )

    @Test
    fun highWaterBaselineLaterRestDateAndLwwOtherKeys() {
        val merged = StateMerge.merge(docA, docB, aUpdatedAt = 1.0, bUpdatedAt = 2.0)
        val json = JSONObject(merged.toJson())

        assertEquals(12, json.getJSONObject("hrvBaseline").getInt("n"))
        assertEquals("2026-06-19", json.getString("restBaselineDate"))
        assertEquals("B", json.getString("coachMemo"))
        assertEquals(600, json.getInt("moveGoal"))
    }

    @Test
    fun baselineHighWaterBeatsNewerAForOtherKeys() {
        val merged = StateMerge.merge(docA, docB, aUpdatedAt = 2.0, bUpdatedAt = 1.0)
        val json = JSONObject(merged.toJson())

        assertEquals(12, json.getJSONObject("hrvBaseline").getInt("n"))
        assertEquals("2026-06-19", json.getString("restBaselineDate"))
        assertEquals("A", json.getString("coachMemo"))
        assertEquals(600, json.getInt("moveGoal"))
    }
}

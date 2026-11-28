package com.tata.whoop.core

/**
 * First-cut PersistedState conflict resolution for local E2EE sync proofing.
 *
 * Baselines use a high-water rule (`n` wins, then updatedAt), `restBaselineDate`
 * keeps the later ISO date, and other top-level keys are unioned with LWW on
 * conflicts. Reconcile with the iOS section/field merge before enabling real sync.
 */
object StateMerge {
    private val baselineKeys = setOf(
        "hrvBaseline",
        "rhrBaseline",
        "respBaseline",
        "sleepBaseline",
        "tempBaseline",
        "restHRBaseline",
        "restHRVBaseline",
        "restTempBaseline",
    )

    fun merge(
        a: PersistedStateDoc,
        b: PersistedStateDoc,
        aUpdatedAt: Double,
        bUpdatedAt: Double,
    ): PersistedStateDoc {
        val merged = PersistedStateDoc.parse(a.toJson())

        baselineKeys.forEach { key ->
            val aBaseline = a.baseline(key)
            val bBaseline = b.baseline(key)
            val winner = when {
                aBaseline == null -> bBaseline
                bBaseline == null -> aBaseline
                bBaseline.n > aBaseline.n -> bBaseline
                aBaseline.n > bBaseline.n -> aBaseline
                bUpdatedAt > aUpdatedAt -> bBaseline
                else -> aBaseline
            }
            if (winner != null) merged.setBaseline(key, winner)
        }

        val aRestDate = a.getString("restBaselineDate")
        val bRestDate = b.getString("restBaselineDate")
        val restDate = when {
            aRestDate == null -> bRestDate
            bRestDate == null -> aRestDate
            bRestDate > aRestDate -> bRestDate
            else -> aRestDate
        }
        if (restDate != null) merged.setString("restBaselineDate", restDate)

        val reserved = baselineKeys + "restBaselineDate"
        (a.keys() + b.keys()).filterNot { it in reserved }.forEach { key ->
            val value = when {
                a.has(key) && b.has(key) -> if (bUpdatedAt > aUpdatedAt) b.getRaw(key) else a.getRaw(key)
                b.has(key) -> b.getRaw(key)
                else -> a.getRaw(key)
            }
            merged.putRaw(key, value)
        }

        return merged
    }
}

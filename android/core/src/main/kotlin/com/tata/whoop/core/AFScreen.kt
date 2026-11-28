package com.tata.whoop.core

data class AFCheck(
    val ts: Double,
    val isIrregular: Boolean,
)

enum class AFStatus {
    clear,
    monitoring,
    flagged,
}

data class AFOutcome(
    val status: AFStatus,
    val recentIrregularCount: Int,
    val validChecksInWindow: Int,
    val lastCheck: Double?,
)

object AFScreen {
    fun evaluate(
        checks: List<AFCheck>,
        now: Double,
        windowHours: Double = 48.0,
        confirmIrregular: Int = 5,
        confirmWindow: Int = 6,
        resetRegular: Int = 3,
    ): AFOutcome {
        val sorted = checks.sortedBy { it.ts }
        if (sorted.isEmpty()) {
            return AFOutcome(
                status = AFStatus.clear,
                recentIrregularCount = 0,
                validChecksInWindow = 0,
                lastCheck = null,
            )
        }

        var status = AFStatus.clear
        var consecutiveRegular = 0
        val windowSeconds = windowHours * 3600.0

        for ((index, check) in sorted.withIndex()) {
            if (check.isIrregular) {
                consecutiveRegular = 0
                val windowStart = check.ts - windowSeconds
                val recent = sorted
                    .subList(0, index + 1)
                    .filter { it.ts >= windowStart }
                    .takeLast(confirmWindow)
                val irregularCount = recent.count { it.isIrregular }
                if (irregularCount >= confirmIrregular) {
                    status = AFStatus.flagged
                } else if (status != AFStatus.flagged) {
                    status = AFStatus.monitoring
                }
            } else {
                consecutiveRegular += 1
                if (consecutiveRegular >= resetRegular) {
                    status = AFStatus.clear
                }
            }
        }

        val displayWindowStart = now - windowSeconds
        val validChecksInWindow = sorted.count { it.ts >= displayWindowStart }
        val recentIrregularCount = sorted.takeLast(confirmWindow).count { it.isIrregular }

        return AFOutcome(
            status = status,
            recentIrregularCount = recentIrregularCount,
            validChecksInWindow = validChecksInWindow,
            lastCheck = sorted.last().ts,
        )
    }
}

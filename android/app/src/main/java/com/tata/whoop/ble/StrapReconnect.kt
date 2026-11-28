package com.tata.whoop.ble

internal class StrapReconnect {
    data class Attempt(val delayMs: Long, val direct: Boolean)

    private var nextDelayMs = INITIAL_DELAY_MS
    private var directAttempts = 0

    fun next(hasDevice: Boolean): Attempt {
        val direct = hasDevice && directAttempts < 2
        val attempt = Attempt(nextDelayMs, direct)
        directAttempts = if (direct) directAttempts + 1 else 0
        nextDelayMs = (nextDelayMs * 2).coerceAtMost(MAX_DELAY_MS)
        return attempt
    }

    fun reset() {
        nextDelayMs = INITIAL_DELAY_MS
        directAttempts = 0
    }

    private companion object {
        const val INITIAL_DELAY_MS = 2_000L
        const val MAX_DELAY_MS = 10_000L
    }
}

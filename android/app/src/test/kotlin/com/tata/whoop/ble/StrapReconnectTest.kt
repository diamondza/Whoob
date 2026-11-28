package com.tata.whoop.ble

import org.junit.Assert.assertEquals
import org.junit.Test

class StrapReconnectTest {
    @Test
    fun consecutiveFailuresBackOffAndPeriodicallyRediscoverTheStrap() {
        val reconnect = StrapReconnect()
        val attempts = List(6) { reconnect.next(hasDevice = true) }

        assertEquals(listOf(2_000L, 4_000L, 8_000L, 10_000L, 10_000L, 10_000L), attempts.map { it.delayMs })
        assertEquals(listOf(true, true, false, true, true, false), attempts.map { it.direct })
    }

    @Test
    fun scansWithoutAKnownDeviceAndResetsAfterAStableConnection() {
        val reconnect = StrapReconnect()
        assertEquals(StrapReconnect.Attempt(2_000L, direct = false), reconnect.next(hasDevice = false))
        assertEquals(StrapReconnect.Attempt(4_000L, direct = true), reconnect.next(hasDevice = true))

        reconnect.reset()
        assertEquals(StrapReconnect.Attempt(2_000L, direct = true), reconnect.next(hasDevice = true))
    }
}

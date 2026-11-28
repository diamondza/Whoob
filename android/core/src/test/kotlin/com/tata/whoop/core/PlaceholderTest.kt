package com.tata.whoop.core

import org.junit.Assert.assertEquals
import org.junit.Test

class PlaceholderTest {
    @Test
    fun ping_returnsReady() {
        assertEquals("core-ready", Placeholder.ping())
    }
}

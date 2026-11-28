package com.tata.whoop.e2ee

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class SyncRoundTripTest {
    private val snapshot = """
        {"hrvBaseline":{"alpha":0.25,"n":8,"mean":51.7,"variance":12.5},"restBaselineDate":"2026-06-19"}
    """.trimIndent().toByteArray(Charsets.UTF_8)

    @Test
    fun roundTripDeviceAndRecovery() {
        val env = E2EEVault.enroll(
            snapshot,
            "deviceA",
            1.0,
            "device-secret",
            "correct horse battery staple",
        )
        val env2 = Envelope.fromJson(env.toJson())

        assertArrayEquals(snapshot, E2EEVault.unlock(env2, "deviceA", "device-secret"))
        assertArrayEquals(snapshot, E2EEVault.unlockWithRecovery(env2, "correct horse battery staple"))
    }

    @Test
    fun wrongSecretThrows() {
        val env = E2EEVault.enroll(
            snapshot,
            "deviceA",
            1.0,
            "device-secret",
            "correct horse battery staple",
        )

        assertThrowsCrypto { E2EEVault.unlock(env, "deviceA", "bad") }
        val missing = assertThrowsCrypto { E2EEVault.unlock(env, "deviceB", "x") }
        assertEquals("missingWrap", missing.message)
    }

    @Test
    fun enrollNewDevice() {
        val env = E2EEVault.enroll(
            snapshot,
            "deviceA",
            1.0,
            "device-secret",
            "correct horse battery staple",
        )
        val env2 = E2EEVault.enrollNewDevice(
            env,
            "correct horse battery staple",
            "deviceB",
            "secretB",
        )

        assertArrayEquals(snapshot, E2EEVault.unlock(env2, "deviceB", "secretB"))
        assertEquals(listOf("deviceA", "deviceB"), E2EEVault.enrolledDevices(env2))
        assertTrue(E2EEVault.hasDeviceSlot(env2, "deviceB"))
    }

    private fun assertThrowsCrypto(block: () -> Unit): CryptoException {
        try {
            block()
        } catch (e: CryptoException) {
            return e
        }
        throw AssertionError("Expected CryptoException")
    }
}

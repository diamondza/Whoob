package com.tata.whoop.sync

import com.tata.whoop.core.PersistedStateDoc
import com.tata.whoop.core.StateMerge
import com.tata.whoop.e2ee.E2EEVault
import com.tata.whoop.e2ee.Envelope
import com.tata.whoop.e2ee.HLC
import kotlinx.coroutines.test.runTest
import org.json.JSONObject
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Test
import java.net.URL

class SyncEngineTest {
    private val recoveryPhrase = "correct horse battery staple"
    private val baseUrl = "https://unit.test"

    @Test
    fun firstSyncUploads() = runTest {
        val server = FakeSyncServer()
        val client = SyncClient(baseUrl, FakeTokenProvider, server)
        val snapshot = snapshot(n = 8, memo = "A")

        val result = engine(client, "deviceA", "secretA").sync(snapshot, localUpdatedAt = 1.0, nowMillis = 1_000)

        assertEquals("uploaded-first", result.outcome)
        assertNotNull(result.pushedVersion)
        assertNull(result.mergedSnapshot)
        val env = server.storedEnvelope()
        assertArrayEquals(snapshot, E2EEVault.unlock(env, "deviceA", "secretA"))
    }

    @Test
    fun secondDeviceUnlocksWithRecoveryEnrollsDeviceSlotAndPushes() = runTest {
        val server = FakeSyncServer()
        val clientA = SyncClient(baseUrl, FakeTokenProvider, server)
        val snapshotA = snapshot(n = 8, memo = "A")
        engine(clientA, "deviceA", "secretA").sync(snapshotA, localUpdatedAt = 1.0, nowMillis = 1_000)

        val clientB = SyncClient(baseUrl, FakeTokenProvider, server)
        val snapshotB = snapshot(n = 12, memo = "B")
        val result = engine(clientB, "deviceB", "secretB").sync(snapshotB, localUpdatedAt = 2.0, nowMillis = 2_000)

        assertEquals("merged", result.outcome)
        assertNotNull(result.pushedVersion)
        val envB = server.storedEnvelope()
        val expected = StateMerge.merge(
            PersistedStateDoc.parse(snapshotB.toString(Charsets.UTF_8)),
            PersistedStateDoc.parse(snapshotA.toString(Charsets.UTF_8)),
            aUpdatedAt = 2.0,
            bUpdatedAt = 1.0,
        ).toJson().toByteArray(Charsets.UTF_8)
        assertArrayEquals(expected, E2EEVault.unlock(envB, "deviceA", "secretA"))
        assertArrayEquals(expected, E2EEVault.unlock(envB, "deviceB", "secretB"))
    }

    @Test
    fun conflictRePullsAndEventuallyMerges() = runTest {
        val server = FakeSyncServer()
        val clientA = SyncClient(baseUrl, FakeTokenProvider, server)
        val snapshotA = snapshot(n = 8, memo = "A")
        engine(clientA, "deviceA", "secretA").sync(snapshotA, localUpdatedAt = 1.0, nowMillis = 1_000)

        server.conflictOnceWith(
            version = HLC.origin("deviceA").tick(5_000).packed,
            envelope = E2EEVault.enroll(snapshot(n = 9, memo = "server"), "deviceA", 3.0, "secretA", recoveryPhrase),
        )
        val clientB = SyncClient(baseUrl, FakeTokenProvider, server)
        val result = engine(clientB, "deviceB", "secretB").sync(
            snapshot(n = 12, memo = "B"),
            localUpdatedAt = 2.0,
            nowMillis = 2_000,
        )

        assertEquals("merged", result.outcome)
        assertNotNull(result.pushedVersion)
    }

    @Test
    fun highWaterMergeRunsOnDecryptedSnapshots() = runTest {
        val server = FakeSyncServer()
        val clientA = SyncClient(baseUrl, FakeTokenProvider, server)
        engine(clientA, "deviceA", "secretA").sync(snapshot(n = 8, memo = "A"), localUpdatedAt = 1.0, nowMillis = 1_000)

        val clientB = SyncClient(baseUrl, FakeTokenProvider, server)
        engine(clientB, "deviceB", "secretB").sync(snapshot(n = 12, memo = "B"), localUpdatedAt = 2.0, nowMillis = 2_000)

        val serverSnapshot = E2EEVault.unlock(server.storedEnvelope(), "deviceB", "secretB")
        val json = JSONObject(serverSnapshot.toString(Charsets.UTF_8))
        assertEquals(12, json.getJSONObject("hrvBaseline").getInt("n"))
    }

    private fun engine(client: SyncClient, deviceId: String, secret: String): SyncEngine =
        SyncEngine(
            client = client,
            deviceId = deviceId,
            deviceSecret = secret,
            recoveryPhrase = recoveryPhrase,
            node = deviceId,
        )

    private fun snapshot(n: Int, memo: String): ByteArray =
        JSONObject()
            .put(
                "hrvBaseline",
                JSONObject()
                    .put("alpha", 0.25)
                    .put("n", n)
                    .put("mean", 50.0 + n)
                    .put("variance", 12.5),
            )
            .put("restBaselineDate", "2026-06-19")
            .put("coachMemo", memo)
            .toString()
            .toByteArray(Charsets.UTF_8)

    private object FakeTokenProvider : TokenProvider {
        override val provider: String = "google"
        override suspend fun idToken(): String = "test"
    }

    private class FakeSyncServer : HttpTransport {
        private var cell: Pair<String, String>? = null
        private var conflictOnce: Pair<String, String>? = null

        override suspend fun send(
            method: String,
            url: String,
            headers: Map<String, String>,
            body: String?,
        ): Pair<Int, String> {
            assertEquals("Bearer test", headers["Authorization"])
            assertEquals("google", headers["x-auth-provider"])

            return when (path(url)) {
                "/v1/meta" -> getMeta()
                "/v1/blob" -> when (method) {
                    "GET" -> getBlob()
                    "PUT" -> putBlob(body ?: error("PUT body required"))
                    else -> 405 to JSONObject().put("error", "method not allowed").toString()
                }
                "/v1/account" -> {
                    cell = null
                    200 to JSONObject().put("deleted", true).toString()
                }
                else -> 404 to JSONObject().put("error", "not found").toString()
            }
        }

        fun storedEnvelope(): Envelope {
            val (_, envelopeJson) = cell ?: error("missing server blob")
            return Envelope.fromJson(envelopeJson)
        }

        fun conflictOnceWith(version: String, envelope: Envelope) {
            conflictOnce = version to envelope.toJson()
        }

        private fun getMeta(): Pair<Int, String> {
            val (version, envelopeJson) = cell ?: return noBlob()
            val envelope = Envelope.fromJson(envelopeJson)
            return 200 to JSONObject()
                .put("version", version)
                .put("updatedAt", envelope.updatedAt)
                .put("deviceId", envelope.device)
                .toString()
        }

        private fun getBlob(): Pair<Int, String> {
            val (version, envelopeJson) = cell ?: return noBlob()
            return 200 to JSONObject()
                .put("version", version)
                .put("envelope", JSONObject(envelopeJson))
                .toString()
        }

        private fun putBlob(body: String): Pair<Int, String> {
            conflictOnce?.let {
                cell = it
                conflictOnce = null
            }

            val json = JSONObject(body)
            val version = json.getString("version")
            val stored = cell
            if (stored != null && version <= stored.first) {
                return 409 to JSONObject()
                    .put("error", "version conflict")
                    .put("serverVersion", stored.first)
                    .toString()
            }

            cell = version to json.getJSONObject("envelope").toString()
            return 200 to JSONObject().put("version", version).toString()
        }

        private fun noBlob(): Pair<Int, String> = 404 to JSONObject().put("error", "no blob").toString()

        private fun path(url: String): String = URL(url).path
    }
}

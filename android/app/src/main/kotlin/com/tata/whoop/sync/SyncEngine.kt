package com.tata.whoop.sync

import com.tata.whoop.core.PersistedStateDoc
import com.tata.whoop.core.StateMerge
import com.tata.whoop.e2ee.CryptoException
import com.tata.whoop.e2ee.E2EESync
import com.tata.whoop.e2ee.E2EEVault
import com.tata.whoop.e2ee.HLC

data class SyncResult(
    val mergedSnapshot: ByteArray?,
    val pushedVersion: String?,
    val outcome: String,
)

class SyncEngine(
    private val client: SyncClient,
    private val deviceId: String,
    private val deviceSecret: String,
    private val recoveryPhrase: String,
    private val node: String,
) {
    suspend fun sync(localSnapshot: ByteArray, localUpdatedAt: Double, nowMillis: Long): SyncResult {
        repeat(MAX_RETRIES) {
            val remote = client.getBlob()
            if (remote == null) {
                val env = E2EEVault.enroll(localSnapshot, deviceId, localUpdatedAt, deviceSecret, recoveryPhrase)
                val version = HLC.origin(node).tick(nowMillis).packed
                when (val put = client.putBlob(version, env)) {
                    is PutResult.Ok -> return SyncResult(null, version, "uploaded-first")
                    is PutResult.Conflict -> return@repeat
                    is PutResult.Error -> throw IllegalStateException("PUT /v1/blob failed: ${put.code} ${put.message}")
                }
            } else {
                val unlock = unlockRemote(remote)
                val localDoc = PersistedStateDoc.parse(localSnapshot.toString(Charsets.UTF_8))
                val remoteDoc = PersistedStateDoc.parse(unlock.snapshot.toString(Charsets.UTF_8))
                val merged = StateMerge.merge(
                    localDoc,
                    remoteDoc,
                    aUpdatedAt = localUpdatedAt,
                    bUpdatedAt = remote.envelope.updatedAt,
                )
                val mergedBytes = merged.toJson().toByteArray(Charsets.UTF_8)

                if (mergedBytes.contentEquals(unlock.snapshot) && !unlock.needEnrollDevice) {
                    return SyncResult(
                        mergedSnapshot = mergedBytes.takeUnless { it.contentEquals(localSnapshot) },
                        pushedVersion = null,
                        outcome = "up-to-date",
                    )
                }

                val base = if (unlock.needEnrollDevice) {
                    E2EEVault.enrollNewDevice(remote.envelope, recoveryPhrase, deviceId, deviceSecret)
                } else {
                    remote.envelope
                }
                val newEnv = E2EESync.reseal(
                    base,
                    unlockLabel = E2EEVault.deviceLabel(deviceId),
                    secret = deviceSecret,
                    newSnapshot = mergedBytes,
                    updatedAt = nowMillis / 1000.0,
                    device = deviceId,
                )
                val remoteHlc = HLC.parse(remote.version) ?: HLC.origin(node)
                // receive(remoteHlc, now) advances the local node past the observed remote version.
                val newVersion = HLC.origin(node).receive(remoteHlc, nowMillis).packed
                when (val put = client.putBlob(newVersion, newEnv)) {
                    is PutResult.Ok -> return SyncResult(
                        mergedSnapshot = mergedBytes.takeUnless { it.contentEquals(localSnapshot) },
                        pushedVersion = newVersion,
                        outcome = "merged",
                    )
                    is PutResult.Conflict -> return@repeat
                    is PutResult.Error -> throw IllegalStateException("PUT /v1/blob failed: ${put.code} ${put.message}")
                }
            }
        }

        return SyncResult(null, null, "conflict-retry-exhausted")
    }

    private fun unlockRemote(remote: RemoteBlob): UnlockResult {
        return try {
            UnlockResult(E2EEVault.unlock(remote.envelope, deviceId, deviceSecret), needEnrollDevice = false)
        } catch (e: CryptoException) {
            if (e.message != "missingWrap") throw e
            UnlockResult(E2EEVault.unlockWithRecovery(remote.envelope, recoveryPhrase), needEnrollDevice = true)
        }
    }

    private data class UnlockResult(
        val snapshot: ByteArray,
        val needEnrollDevice: Boolean,
    )

    private companion object {
        const val MAX_RETRIES = 4
    }
}

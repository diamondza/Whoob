package com.tata.whoop.sync

import com.tata.whoop.e2ee.E2EEVault
import com.tata.whoop.e2ee.Envelope

data class RoundTripResult(
    val ok: Boolean,
    val snapshotBytes: Int,
    val envelopeBytes: Int,
    val deviceUnlockOk: Boolean,
    val recoveryUnlockOk: Boolean,
    val detail: String,
)

object SyncCrypto {
    fun selftest(
        snapshot: ByteArray,
        deviceId: String,
        deviceSecret: String,
        recoveryPhrase: String,
        updatedAt: Double,
    ): RoundTripResult {
        return try {
            val enrolled = E2EEVault.enroll(snapshot, deviceId, updatedAt, deviceSecret, recoveryPhrase)
            val envelopeJson = enrolled.toJson()
            val envelope = Envelope.fromJson(envelopeJson)
            val deviceSnapshot = E2EEVault.unlock(envelope, deviceId, deviceSecret)
            val recoverySnapshot = E2EEVault.unlockWithRecovery(envelope, recoveryPhrase)
            val deviceOk = deviceSnapshot.contentEquals(snapshot)
            val recoveryOk = recoverySnapshot.contentEquals(snapshot)
            val ok = deviceOk && recoveryOk
            RoundTripResult(
                ok = ok,
                snapshotBytes = snapshot.size,
                envelopeBytes = envelopeJson.toByteArray(Charsets.UTF_8).size,
                deviceUnlockOk = deviceOk,
                recoveryUnlockOk = recoveryOk,
                detail = if (ok) {
                    "v1 enroll->unlock OK; env=${envelopeJson.toByteArray(Charsets.UTF_8).size}B"
                } else {
                    "v1 enroll->unlock mismatch; device=$deviceOk recovery=$recoveryOk"
                },
            )
        } catch (e: Exception) {
            RoundTripResult(
                ok = false,
                snapshotBytes = snapshot.size,
                envelopeBytes = 0,
                deviceUnlockOk = false,
                recoveryUnlockOk = false,
                detail = "v1 enroll->unlock failed: ${e.message ?: e::class.java.simpleName}",
            )
        }
    }
}

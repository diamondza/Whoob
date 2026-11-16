package com.tata.whoop.e2ee

import java.security.MessageDigest

/** Kotlin mirror of iOS `E2EEVault` (P6) — identical account-id derivation, wrap labels, and recovery normalization
 *  so the SAME account works across iOS and Android. */
object E2EEVault {
  const val recoveryLabel = "recovery"
  fun deviceLabel(deviceId: String) = "device:$deviceId"

  /** Must equal iOS `makeAccountId` and the Worker's derivation: hex(SHA-256("<provider>:<sub>")). */
  fun makeAccountId(provider: String, subject: String): String =
    MessageDigest.getInstance("SHA-256").digest("$provider:$subject".toByteArray(Charsets.UTF_8))
      .joinToString("") { "%02x".format(it) }

  /** Same canonicalization as iOS: lowercase, collapse [space/newline/tab/CR] runs to single spaces. Recovery only. */
  fun normalizeRecovery(phrase: String): String =
    phrase.lowercase().split(Regex("[ \\n\\t\\r]+")).filter { it.isNotEmpty() }.joinToString(" ")

  fun enroll(snapshot: ByteArray, deviceId: String, updatedAt: Double, deviceSecret: String, recoveryPhrase: String): Envelope =
    E2EESync.encrypt(snapshot, mapOf(deviceLabel(deviceId) to deviceSecret, recoveryLabel to normalizeRecovery(recoveryPhrase)), updatedAt, deviceId)

  fun unlock(env: Envelope, deviceId: String, deviceSecret: String): ByteArray =
    E2EESync.decrypt(env, deviceLabel(deviceId), deviceSecret)

  fun unlockWithRecovery(env: Envelope, phrase: String): ByteArray =
    E2EESync.decrypt(env, recoveryLabel, normalizeRecovery(phrase))

  fun enrollNewDevice(env: Envelope, recoveryPhrase: String, deviceId: String, deviceSecret: String): Envelope =
    E2EESync.rewrap(env, recoveryLabel, normalizeRecovery(recoveryPhrase), deviceLabel(deviceId), deviceSecret)

  fun enrolledDevices(env: Envelope): List<String> =
    env.wraps.keys.filter { it.startsWith("device:") }.map { it.removePrefix("device:") }.sorted()

  fun hasDeviceSlot(env: Envelope, deviceId: String): Boolean = env.wraps.containsKey(deviceLabel(deviceId))
}

/** Kotlin mirror of iOS `HLC` — identical packed format + total order so versions are cross-platform comparable. */
data class HLC(val wall: Long, val counter: Int, val node: String) : Comparable<HLC> {
  fun tick(physicalMillis: Long): HLC {
    val l = maxOf(wall, physicalMillis)
    return HLC(l, if (l == wall) counter + 1 else 0, node)
  }
  fun receive(remote: HLC, physicalMillis: Long): HLC {
    val l = maxOf(wall, remote.wall, physicalMillis)
    val c = when {
      l == wall && l == remote.wall -> maxOf(counter, remote.counter) + 1
      l == wall -> counter + 1
      l == remote.wall -> remote.counter + 1
      else -> 0
    }
    return HLC(l, c, node)
  }
  override fun compareTo(other: HLC): Int {
    if (wall != other.wall) return wall.compareTo(other.wall)
    if (counter != other.counter) return counter.compareTo(other.counter)
    return node.compareTo(other.node)
  }
  val packed: String get() =
    wall.toString().padStart(15, '0') + ":" + counter.toString().padStart(6, '0') + ":" + node

  companion object {
    fun origin(node: String) = HLC(0, 0, node)
    fun parse(s: String): HLC? {
      val parts = s.split(":", limit = 3)
      if (parts.size != 3) return null
      val w = parts[0].toLongOrNull() ?: return null
      val c = parts[1].toIntOrNull() ?: return null
      return HLC(w, c, parts[2])
    }
  }
}

package com.tata.whoop.e2ee

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Cross-platform interop proof (P6). `iosEnvelope` is a REAL envelope produced by the iOS Swift `E2EESync.encrypt`
 * (captured verbatim from the WhoopCore test suite). If Android's crypto (HKDF + AES-GCM `.combined` layout + AAD
 * binding + base64 wire) matches iOS byte-for-byte, these decrypts succeed. Run in Android Studio / `gradle test`.
 */
class E2EEInteropTest {

  // Produced on iOS by: E2EESync.encrypt({"hello":"from-ios","hr":72},
  //   secrets=["device:dev1":"sek-device","recovery":"alpha bravo charlie"], updatedAt=1234, device="dev1")
  private val iosEnvelope = """
    {"blob":"nzRbU/IESC6RXVXgZEhA/pFXlIFi+ivXtvN10SMwJezFsg/wW8NuoOfHpP7nIV8PfCCAXmWavyk=",
     "wraps":{"recovery":"UXLXM0jsykmn5/nsncuZ+AlFdrySjExZVxjYNqp4yhHUdeZud48M2XKPIdlgyftNJt9NvmINUzek2kF5",
              "device:dev1":"rQguXYiyeyIhJthJp1mtRSjKbH6g27HuexfIyYs+gC3zi7G1/BZoF1oT4x5zQw/zmIDxUNgS6Q42ugNZ"},
     "v":1,"updatedAt":1234,"device":"dev1","kdfSalt":"3buizsWAa1saANwZOHl8fg=="}
  """.trimIndent()

  private val expected = """{"hello":"from-ios","hr":72}"""

  @Test fun androidDecryptsIOSEnvelopeWithDeviceSecret() {
    val env = Envelope.fromJson(iosEnvelope)
    assertEquals(expected, String(E2EEVault.unlock(env, "dev1", "sek-device"), Charsets.UTF_8))
  }

  @Test fun androidDecryptsIOSEnvelopeWithRecoveryPhrase() {
    val env = Envelope.fromJson(iosEnvelope)
    // case + spacing insensitive (normalizeRecovery) — same words still unlock.
    assertEquals(expected, String(E2EEVault.unlockWithRecovery(env, "Alpha   Bravo  Charlie"), Charsets.UTF_8))
  }

  // A REAL iOS v2 (Argon2id) envelope — proves the libsodium KDF matches swift-sodium byte-for-byte.
  private val iosEnvelopeV2 = """
    {"wraps":{"device:dev1":"kfWexXPlBEysZPf74pF/1XJX3gfG/n4lOYHhnNw8HPek5f7je0mdgkjLVzl+2bEjQfW81k+en8Pqwf7O",
              "recovery":"ATqk82JD0BkLJSEC2GjYQdVc1oAPxdOi4u39dzVT5DjZ5TxR7czQJ/FgChby4YkoWH9NQZEnp+KUNipV"},
     "blob":"mZ5w2zX4RuSQsyjFRNL5YOd8Ml/MhHsC5obE5tKUk0UR3XsuWtTECSeWudAmCmNIYIiibsSLudnmMPs=",
     "device":"dev1","updatedAt":5678,"kdfSalt":"dqDNjmyT1V7nk+NFt3ZtUA==","v":2}
  """.trimIndent()

  @Test fun androidDecryptsIOSv2Argon2idEnvelope() {
    val env = Envelope.fromJson(iosEnvelopeV2)
    val want = """{"hello":"from-ios-v2","hr":80}"""
    assertEquals(want, String(E2EEVault.unlock(env, "dev1", "sek-device"), Charsets.UTF_8))
    assertEquals(want, String(E2EEVault.unlockWithRecovery(env, "alpha bravo charlie"), Charsets.UTF_8))
  }

  // Android-native v2 round-trip (encrypt + decrypt under Argon2id).
  @Test fun kotlinV2RoundTrips() {
    val env = E2EESync.encrypt("hi-v2".toByteArray(), mapOf("device:d" to "s"), 0.0, "d", 2)
    assertEquals(2, env.v)
    assertArrayEquals("hi-v2".toByteArray(), E2EESync.decrypt(env, "device:d", "s"))
  }

  @Test fun wrongSecretThrows() {
    val env = Envelope.fromJson(iosEnvelope)
    try { E2EEVault.unlock(env, "dev1", "nope"); assertTrue(false) } catch (e: CryptoException) { assertEquals("badSecret", e.message) }
  }

  // The account id must match iOS + the Cloudflare Worker exactly (locked vector).
  @Test fun accountIdMatchesCrossPlatformContract() {
    assertEquals("f1ec0ee576744543de54885a341e7f554c6bf0f432afbb81a6d8bbc9ef2f9bfc",
      E2EEVault.makeAccountId("apple", "000123.abc"))
  }

  // Android-native round-trip + the key-hierarchy ops (rewrap = add device without re-encrypt; reseal = new data).
  @Test fun kotlinRoundTripAndKeyHierarchy() {
    val env = E2EEVault.enroll("hi".toByteArray(), "iphone", 1.0, "phone-sec", "amber river stone")
    assertArrayEquals("hi".toByteArray(), E2EEVault.unlock(env, "iphone", "phone-sec"))
    val env2 = E2EEVault.enrollNewDevice(env, "amber river stone", "ipad", "pad-sec")
    assertTrue(env2.blob.contentEquals(env.blob))                          // rewrap: no re-encryption
    assertArrayEquals("hi".toByteArray(), E2EEVault.unlock(env2, "ipad", "pad-sec"))
    assertEquals(listOf("ipad", "iphone"), E2EEVault.enrolledDevices(env2))
    val env3 = E2EESync.reseal(env2, E2EEVault.deviceLabel("iphone"), "phone-sec", "bye".toByteArray(), 2.0, "iphone")
    assertArrayEquals("bye".toByteArray(), E2EEVault.unlockWithRecovery(env3, "amber river stone"))  // recovery still valid
  }

  @Test fun hlcPackedMatchesIOSFormat() {
    assertEquals("000000000000099:000001:A", HLC(99, 1, "A").packed)
    assertEquals(HLC(99, 1, "A"), HLC.parse("000000000000099:000001:A"))
  }
}

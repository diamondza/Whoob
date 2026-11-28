package com.tata.whoop.e2ee

import com.goterl.lazysodium.Sodium
import com.goterl.lazysodium.interfaces.PwHash
import org.json.JSONObject
import java.security.SecureRandom
import javax.crypto.Cipher
import javax.crypto.Mac
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec
import java.util.Base64

/**
 * Kotlin mirror of the iOS WhoopCore `E2EESync` envelope (PLAN-E2EE-SYNC.md **P6** — the payoff of choosing
 * E2EE-over-CloudKit: ONE crypto + sync contract serves both platforms).
 *
 * BYTE-COMPATIBLE with iOS so an envelope encrypted on iPhone decrypts on Android and vice-versa:
 *  - AES-256-GCM, ciphertext layout = `nonce(12) || ciphertext || tag(16)` (== CryptoKit `.combined`).
 *  - Wrap keys via HKDF-SHA256 (RFC 5869) with the same salt + `info = "e2ee-wrap-v1"`.
 *  - AAD binding identical: blob ↔ `"e2ee-blob:v<v>:" + salt`, each wrap ↔ `"e2ee-wrap:<label>:" + salt`.
 *  - `Data` fields are standard Base64 strings on the JSON wire (matches Swift `JSONEncoder`).
 *
 * PRODUCTION swaps the wrap KDF HKDF→Argon2id (kotlin-multiplatform-libsodium) exactly as iOS does; envelope frozen.
 */
data class Envelope(
  val v: Int,
  val kdfSalt: ByteArray,
  val blob: ByteArray,
  val wraps: Map<String, ByteArray>,
  val updatedAt: Double,
  val device: String,
) {
  fun toJson(): String {
    val o = JSONObject()
    o.put("v", v); o.put("kdfSalt", b64(kdfSalt)); o.put("blob", b64(blob))
    val w = JSONObject(); for ((k, vv) in wraps) w.put(k, b64(vv)); o.put("wraps", w)
    o.put("updatedAt", updatedAt); o.put("device", device)
    return o.toString()
  }
  companion object {
    fun fromJson(s: String): Envelope {
      val o = JSONObject(s)
      val w = o.getJSONObject("wraps")
      val wraps = HashMap<String, ByteArray>()
      for (k in w.keys()) wraps[k] = unb64(w.getString(k))
      return Envelope(o.getInt("v"), unb64(o.getString("kdfSalt")), unb64(o.getString("blob")),
        wraps, o.getDouble("updatedAt"), o.getString("device"))
    }
  }
}

class CryptoException(message: String) : Exception(message)

object E2EESync {
  private val rng = SecureRandom()
  /** Native libsodium provider for Argon2id (v2 wrap KDF). Default constructs `SodiumJava` via REFLECTION so this
   *  shared module never hard-references the `SodiumJava` class — an Android build ships `lazysodium-android`
   *  (which has `SodiumAndroid`, not `SodiumJava`) and overrides this with `{ SodiumAndroid() }` at startup. Typed as
   *  the common `Sodium` base. v1 (HKDF) never reads `sodium`, so the provider is only invoked for v2 envelopes. */
  var sodiumProvider: () -> Sodium = {
    Class.forName("com.goterl.lazysodium.SodiumJava").getDeclaredConstructor().newInstance() as Sodium
  }
  private val sodium: Sodium by lazy { sodiumProvider() }

  fun blobAAD(v: Int, salt: ByteArray) = "e2ee-blob:v$v:".toByteArray(Charsets.UTF_8) + salt
  fun wrapAAD(label: String, salt: ByteArray) = "e2ee-wrap:$label:".toByteArray(Charsets.UTF_8) + salt

  /** Wrap-key derivation by ENVELOPE VERSION, mirroring iOS exactly:
   *   v1 = HKDF-SHA256 (RFC 5869) — interop/PoC, proven byte-identical to CryptoKit.
   *   v2 = Argon2id (libsodium) — production, proven byte-identical to iOS swift-sodium (a v2 envelope created on
   *        iPhone decrypts here; see VerifyV2.java / the interop test).
   */
  fun wrapKey(secret: String, salt: ByteArray, v: Int): ByteArray =
    if (v >= 2) argon2idKey(secret, salt) else {
      val prk = hmac(salt, secret.toByteArray(Charsets.UTF_8))                       // HKDF-Extract
      val okm = hmac(prk, "e2ee-wrap-v1".toByteArray(Charsets.UTF_8) + byteArrayOf(0x01))  // HKDF-Expand T(1)
      okm.copyOf(32)
    }

  /** Argon2id (v2) — SAME params as iOS `E2EESync.argon2idKey`: Interactive (ops=2, mem=64 MiB), Argon2id13, 16-byte
   *  salt. crypto_pwhash returns 0 on success; a non-zero result is catastrophic OOM → throw (retryable, never a
   *  weaker fallback that would derive a different key). */
  private fun argon2idKey(secret: String, salt: ByteArray): ByteArray {
    require(salt.size == PwHash.SALTBYTES) { "Argon2id salt must be ${PwHash.SALTBYTES} bytes" }
    val key = ByteArray(32)
    val pw = secret.toByteArray(Charsets.UTF_8)
    val rc = sodium.crypto_pwhash(key, key.size.toLong(), pw, pw.size.toLong(), salt,
      PwHash.OPSLIMIT_INTERACTIVE, PwHash.MEMLIMIT_INTERACTIVE, PwHash.Alg.PWHASH_ALG_ARGON2ID13.value)
    if (rc != 0) throw CryptoException("kdfFailed")
    return key
  }
  private fun hmac(key: ByteArray, data: ByteArray): ByteArray =
    Mac.getInstance("HmacSHA256").apply { init(SecretKeySpec(key, "HmacSHA256")) }.doFinal(data)

  private fun sealGCM(key: ByteArray, plaintext: ByteArray, aad: ByteArray): ByteArray {
    val iv = ByteArray(12).also { rng.nextBytes(it) }
    val c = Cipher.getInstance("AES/GCM/NoPadding")
    c.init(Cipher.ENCRYPT_MODE, SecretKeySpec(key, "AES"), GCMParameterSpec(128, iv))
    c.updateAAD(aad)
    return iv + c.doFinal(plaintext)                       // iv || (ciphertext||tag) == CryptoKit .combined
  }
  private fun openGCM(key: ByteArray, combined: ByteArray, aad: ByteArray): ByteArray {
    if (combined.size < 12 + 16) throw CryptoException("short")
    val c = Cipher.getInstance("AES/GCM/NoPadding")
    c.init(Cipher.DECRYPT_MODE, SecretKeySpec(key, "AES"), GCMParameterSpec(128, combined.copyOfRange(0, 12)))
    c.updateAAD(aad)
    return c.doFinal(combined.copyOfRange(12, combined.size))
  }

  fun encrypt(snapshot: ByteArray, secrets: Map<String, String>, updatedAt: Double, device: String, v: Int = 1): Envelope {
    val dataKey = ByteArray(32).also { rng.nextBytes(it) }
    val salt = ByteArray(16).also { rng.nextBytes(it) }
    val blob = sealGCM(dataKey, snapshot, blobAAD(v, salt))
    val wraps = HashMap<String, ByteArray>()
    for ((label, secret) in secrets) wraps[label] = sealGCM(wrapKey(secret, salt, v), dataKey, wrapAAD(label, salt))
    return Envelope(v, salt, blob, wraps, updatedAt, device)
  }

  private fun unwrapKey(env: Envelope, label: String, secret: String): ByteArray {
    val wrapped = env.wraps[label] ?: throw CryptoException("missingWrap")
    try { return openGCM(wrapKey(secret, env.kdfSalt, env.v), wrapped, wrapAAD(label, env.kdfSalt)) }
    catch (e: CryptoException) { throw e }
    catch (e: Exception) { throw CryptoException("badSecret") }
  }

  fun decrypt(env: Envelope, label: String, secret: String): ByteArray {
    val dataKey = unwrapKey(env, label, secret)
    try { return openGCM(dataKey, env.blob, blobAAD(env.v, env.kdfSalt)) }
    catch (e: Exception) { throw CryptoException("tamper") }
  }

  fun rewrap(env: Envelope, unlockLabel: String, secret: String, newLabel: String, newSecret: String): Envelope {
    val dataKey = unwrapKey(env, unlockLabel, secret)
    val wraps = HashMap(env.wraps)
    wraps[newLabel] = sealGCM(wrapKey(newSecret, env.kdfSalt, env.v), dataKey, wrapAAD(newLabel, env.kdfSalt))
    return env.copy(wraps = wraps)
  }

  fun reseal(env: Envelope, unlockLabel: String, secret: String, newSnapshot: ByteArray, updatedAt: Double, device: String): Envelope {
    val dataKey = unwrapKey(env, unlockLabel, secret)
    return env.copy(blob = sealGCM(dataKey, newSnapshot, blobAAD(env.v, env.kdfSalt)), updatedAt = updatedAt, device = device)
  }
}

fun b64(b: ByteArray): String = Base64.getEncoder().encodeToString(b)
fun unb64(s: String): ByteArray = Base64.getDecoder().decode(s)

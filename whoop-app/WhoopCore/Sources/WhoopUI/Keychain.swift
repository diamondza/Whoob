import Foundation
import Security

/// Minimal Keychain store for the (optional) LLM API key — never in UserDefaults / never hardcoded.
/// Per-account (multi-account): the key lives under `anthropic_api_key_<activeAccountID>`.
public enum Keychain {
  static var account: String { "anthropic_api_key_\(WhoopBLE.activeAccountID)" }
  static let legacyAccount = "anthropic_api_key"   // pre-account global key (migrated once into the active account)
  static func base(_ acct: String) -> [String: Any] { [kSecClass as String: kSecClassGenericPassword, kSecAttrAccount as String: acct] }

  public static func set(_ value: String) {
    SecItemDelete(base(account) as CFDictionary)
    guard !value.isEmpty, let data = value.data(using: .utf8) else { return }
    var add = base(account); add[kSecValueData as String] = data
    SecItemAdd(add as CFDictionary, nil)
  }
  public static func get() -> String? { read(account) }
  public static func clear() { SecItemDelete(base(account) as CFDictionary) }
  /// Delete a specific account's key (used when an account is deleted — P6).
  public static func clearForAccount(_ id: String) { SecItemDelete(base("anthropic_api_key_\(id)") as CFDictionary) }

  // MARK: - Generic secret storage (E2EE: device secret, device id) — same generic-password class, arbitrary key.
  /// Stored `AfterFirstUnlockThisDeviceOnly`: readable during background relaunch (BLE state restoration) so a
  /// locked device doesn't yield a nil secret, and NEVER synced to iCloud Keychain (a per-device secret must stay
  /// on this device only).
  public static func setSecret(_ value: String, for key: String) {
    SecItemDelete(base(key) as CFDictionary)
    guard !value.isEmpty, let data = value.data(using: .utf8) else { return }
    var add = base(key); add[kSecValueData as String] = data
    add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
    SecItemAdd(add as CFDictionary, nil)
  }
  public static func getSecret(_ key: String) -> String? { read(key) }
  public static func clearSecret(_ key: String) { SecItemDelete(base(key) as CFDictionary) }
  /// Read a secret, generating + persisting one (via `make`) if absent. Used for the stable device id.
  public static func secretOrCreate(_ key: String, make: () -> String) -> String {
    if let v = read(key) { return v }
    let v = make(); setSecret(v, for: key); return v
  }
  /// One-time: copy the pre-account global key into the active account's scoped key.
  static func migrateGlobalToAccount(_ id: String) {
    let scoped = "anthropic_api_key_\(id)"
    guard read(scoped) == nil, let old = read(legacyAccount), let data = old.data(using: .utf8) else { return }
    SecItemDelete(base(scoped) as CFDictionary)
    var add = base(scoped); add[kSecValueData as String] = data
    SecItemAdd(add as CFDictionary, nil)
  }
  private static func read(_ acct: String) -> String? {
    var q = base(acct); q[kSecReturnData as String] = true; q[kSecMatchLimit as String] = kSecMatchLimitOne
    var out: AnyObject?
    guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
    return String(data: d, encoding: .utf8)
  }
}

import Foundation
import WhoopCore
#if os(iOS)
import AuthenticationServices
import UIKit

/// Google OAuth for an installed iOS app via the **PKCE** flow (a "public" client — NO client secret in the app):
/// `ASWebAuthenticationSession` gets an authorization code, then the token endpoint is called with the `code_verifier`
/// to obtain an **id-token** (JWT) + a **refresh token**. The Worker verifies the id-token against Google's JWKS; the
/// refresh token (stored by the caller in the Keychain) gives SILENT background refresh — no client secret, no SDK.
///
/// Configuration (the app owner does this ONCE; end users just tap + log in with their own Google account):
///   • a Google Cloud OAuth **iOS client id** in Info.plist under `GIDClientID`, and
///   • its reversed-client-id URL scheme in `CFBundleURLTypes` (see GOOGLE-SIGNIN-SETUP.md).
@MainActor
final class GoogleAuth: NSObject, ASWebAuthenticationPresentationContextProviding {
  struct Tokens { let idToken: String; let refreshToken: String?; let expiresIn: Double }
  enum AuthError: Error { case noCode, badTokenResponse, notConfigured, denied(String) }

  // application/x-www-form-urlencoded safe set = RFC 3986 unreserved. Everything else percent-encodes correctly
  // (Google decodes losslessly). Avoids `.alphanumerics`, which over-escapes but is correct only by tolerance.
  private static let formAllowed = CharacterSet(charactersIn:
    "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

  private let clientID: String
  private var session: ASWebAuthenticationSession?      // retained while presenting

  init(clientID: String) { self.clientID = clientID }

  /// Google iOS client id `NNN-xxx.apps.googleusercontent.com` → reversed scheme `com.googleusercontent.apps.NNN-xxx`.
  private var reversedClientID: String {
    "com.googleusercontent.apps." + clientID.replacingOccurrences(of: ".apps.googleusercontent.com", with: "")
  }
  private var redirectURI: String { "\(reversedClientID):/oauth2redirect" }

  /// Full interactive sign-in: authorize (web) → exchange code → tokens.
  func signIn() async throws -> Tokens {
    guard !clientID.isEmpty else { throw AuthError.notConfigured }
    let verifier = PKCE.verifier()
    var comps = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
    comps.queryItems = [
      .init(name: "client_id", value: clientID),
      .init(name: "redirect_uri", value: redirectURI),
      .init(name: "response_type", value: "code"),
      .init(name: "scope", value: "openid email"),
      .init(name: "code_challenge", value: PKCE.challenge(verifier)),
      .init(name: "code_challenge_method", value: "S256"),
      .init(name: "access_type", value: "offline"),     // ask for a refresh token
      .init(name: "prompt", value: "consent"),          // ...reliably, even on repeat sign-ins
    ]
    let code = try await authorize(url: comps.url!)
    return try await exchange(code: code, verifier: verifier)
  }

  /// Silent refresh using a stored refresh token (no UI). Returns a fresh id-token.
  func refresh(refreshToken: String) async throws -> Tokens {
    try await tokenRequest([
      "client_id": clientID, "refresh_token": refreshToken, "grant_type": "refresh_token",
    ])
  }

  // MARK: - steps

  private func authorize(url: URL) async throws -> String {
    try await withCheckedThrowingContinuation { cont in
      let s = ASWebAuthenticationSession(url: url, callbackURLScheme: reversedClientID) { callback, err in
        if let err { cont.resume(throwing: err); return }
        let items = callback.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems }
        if let e = items?.first(where: { $0.name == "error" })?.value {   // user denied / consent error
          cont.resume(throwing: AuthError.denied(e)); return
        }
        guard let code = items?.first(where: { $0.name == "code" })?.value
        else { cont.resume(throwing: AuthError.noCode); return }
        cont.resume(returning: code)
      }
      s.presentationContextProvider = self
      session = s
      s.start()
    }
  }

  private func exchange(code: String, verifier: String) async throws -> Tokens {
    try await tokenRequest([
      "client_id": clientID, "code": code, "code_verifier": verifier,
      "grant_type": "authorization_code", "redirect_uri": redirectURI,
    ])
  }

  private func tokenRequest(_ form: [String: String]) async throws -> Tokens {
    var req = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
    req.httpMethod = "POST"
    req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
    req.httpBody = form.map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: Self.formAllowed) ?? $0.value)" }
      .joined(separator: "&").data(using: .utf8)
    let (data, _) = try await URLSession.shared.data(for: req)
    guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let idToken = obj["id_token"] as? String else { throw AuthError.badTokenResponse }
    return Tokens(idToken: idToken, refreshToken: obj["refresh_token"] as? String,
                  expiresIn: (obj["expires_in"] as? Double) ?? 3600)
  }

  func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
    UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first ?? ASPresentationAnchor()
  }
}
#endif

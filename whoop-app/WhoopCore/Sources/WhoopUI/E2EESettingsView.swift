import SwiftUI
import WhoopCore

// P3 UI — on-device E2EE enrollment + recovery (no backend yet). Drives `E2EEManager`. The recovery phrase is
// shown ONCE behind an "I saved it" gate; a verify + a phrase-restore action prove the round-trip on device.
public struct E2EESettingsView: View {
  @StateObject private var mgr: E2EEManager
  @State private var recoveryInput = ""
  @State private var showServerField = false   // the sync server URL is preconfigured; only advanced users open this
  @State private var showDeleteAccount = false
  @ObservedObject private var ble: WhoopBLE   // observed so the adopt prompt (gate) re-renders here too

  public init(ble: WhoopBLE) {
    self.ble = ble
    _mgr = StateObject(wrappedValue: E2EEManager(snapshot: { [weak ble] in ble?.e2eeSnapshot() },
                                                 restore: { [weak ble] d in ble?.e2eeRestore(d) ?? false }))
  }

  public var body: some View {
    Form {
      // Level 1 — your app account (the login that unlocks your data). Level 2 (cloud backup) lives below it.
      if mgr.identity != nil { accountSection }

      Section {
        Text(L("Your data is encrypted on this device before it ever leaves it. Only you hold the keys — the server (and we) can never read it. This is the foundation for private cloud sync across your devices."))
          .font(.footnote).foregroundColor(Color.secondary)
      } header: { Text(L("Cloud backup & sync")) }

      switch mgr.status {
      case .signedOut:    signInSection
      case .signedIn:     enrollSection
      case .enrolled:     enrolledSection
      }

      if let err = mgr.lastError {
        Section { Text(err).font(.footnote).foregroundColor(Color.red) }
      }
    }
    .navigationTitle(L("Account & Sync"))
    .onAppear { mgr.onGateChange = { [weak ble] in ble?.syncDataGate() } }   // sign-in/out here drives the data gate
    .adoptPromptAlert(ble)     // signing in from Settings can trigger the adopt prompt too (P3) — don't get stuck locked
    .sheet(isPresented: Binding(get: { mgr.pendingRecoveryPhrase != nil },
                                set: { if !$0 { } })) {
      if let phrase = mgr.pendingRecoveryPhrase { recoverySheet(phrase) }
    }
  }

  // MARK: Level 1 — app account (the login gate)

  /// Shown whenever signed in: who you are + "Sign out (locks data)". Sign-out hides your data on this device
  /// but keeps it (and your encryption key) — signing back in restores everything.
  private var accountSection: some View {
    Section {
      if let id = mgr.identity {
        infoRow(L("Signed in"), providerLabel(id.provider))
        infoRow(L("Account"), shortID(id.accountId))
      }
      Button(role: .destructive) { mgr.signOut() } label: {
        Label(L("Sign out (locks data)"), systemImage: "lock.fill")
      }
      Text(L("Signing out hides your data on this device until you sign in again. Your data and encryption key stay safe — nothing is deleted."))
        .font(.caption).foregroundColor(Color.secondary)

      Button(role: .destructive) { showDeleteAccount = true } label: {
        Label(L("Delete Account"), systemImage: "trash")
      }
      .confirmationDialog(L("Delete your account and all data?"), isPresented: $showDeleteAccount, titleVisibility: .visible) {
        Button(L("Delete Account"), role: .destructive) {
          Task { await mgr.deleteAccountEverywhere(); ble.deleteCurrentAccountCompletely() }
        }
        Button(L("Cancel"), role: .cancel) {}
      } message: { Text(L("This permanently deletes your account, your on-device health data, and any cloud backup. This can't be undone.")) }
      Text(L("Permanently deletes your account and all your data — on this device and any cloud backup. This can't be undone."))
        .font(.caption).foregroundColor(Color.secondary)
    } header: { Text(L("Your account")) }
  }
  private func providerLabel(_ p: String) -> String {
    switch p { case "apple": return "Apple"; case "google": return "Google"; case "device": return L("This device only"); default: return p.capitalized }
  }

  // MARK: signed out

  private var signInSection: some View {
    Section {
      SignInButtonStack(mgr: mgr)
        .listRowInsets(EdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 8))
        .listRowBackground(Color.clear)
      Text(L("Sign in links your encrypted data to an account so it can sync to your other devices. \"This device only\" works fully offline."))
        .font(.caption).foregroundColor(Color.secondary)
    } header: { Text(L("Sign In")) }
  }

  // MARK: signed in, not enrolled

  private var enrollSection: some View {
    Section {
      Button { mgr.enroll() } label: {
        Label(L("Turn on cloud backup"), systemImage: "lock.shield")
      }
      Text(L("Generates your encryption key and a recovery phrase so you can back up and sync. You'll be asked to write the phrase down. (Your data is already unlocked on this device.)"))
        .font(.caption).foregroundColor(Color.secondary)
    } header: { Text(L("Set Up Encryption")) }
  }

  // MARK: enrolled

  private var enrolledSection: some View {
    Group {
      Section {
        Label(L("Encryption is on"), systemImage: "checkmark.shield.fill").foregroundColor(Color.green)
        if let id = mgr.identity { infoRow(L("Account"), shortID(id.accountId)) }
        HStack {
          Text(L("Recovery phrase")); Spacer()
          Text(mgr.recoverySaved ? L("Saved") : L("Not saved"))
            .foregroundColor(mgr.recoverySaved ? Color.secondary : Color.orange)
        }
        Button { mgr.regenerateRecoveryPhrase() } label: {
          Label(L("Reset recovery phrase"), systemImage: "key.viewfinder")
        }
        if !mgr.recoverySaved {
          Text(L("You haven't confirmed your recovery phrase. Reset it, write the new words down — without it, losing this device means losing your data."))
            .font(.caption).foregroundColor(Color.orange)
        } else {
          Text(L("Forgot your phrase? Reset generates a new one to write down (the old one stops working). Your data stays safe on this device."))
            .font(.caption).foregroundColor(Color.secondary)
        }
      } header: { Text(L("Status")) }

      Section {
        Button { mgr.verifyDeviceUnlock() } label: {
          Label(L("Verify this device can decrypt"), systemImage: "key")
        }
        if let ok = mgr.lastVerifyOK {
          Label(ok ? L("Decryption verified") : L("Verification failed"),
                systemImage: ok ? "checkmark.circle" : "xmark.circle")
            .foregroundColor(ok ? Color.green : Color.red).font(.footnote)
        }
      } header: { Text(L("Check") ) }

      Section {
        Text(L("Simulate recovering on a new device using only your recovery phrase:"))
          .font(.caption).foregroundColor(Color.secondary)
        TextField(L("Enter recovery phrase"), text: $recoveryInput, axis: .vertical)
          .noAutocap()
        Button { _ = mgr.restoreWithRecovery(phrase: recoveryInput) } label: {
          Label(L("Restore from phrase"), systemImage: "arrow.clockwise")
        }.disabled(recoveryInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      } header: { Text(L("Recovery Test")) }

      Section {
        if mgr.identity?.provider == "device" {
          Text(L("Cloud sync needs Sign in with Apple — the local-only identity can't authenticate to the server."))
            .font(.caption).foregroundColor(Color.secondary)
        } else {
          Button { Task { await mgr.syncNow() } } label: {
            HStack {
              Label(L("Sync now"), systemImage: "arrow.triangle.2.circlepath")
              if mgr.syncing { Spacer(); ProgressView() }
            }
          }.disabled(mgr.syncing)
          DisclosureGroup(isExpanded: $showServerField) {           // server is preconfigured — only self-hosters change it
            TextField(L("Sync server URL (https://…)"), text: $mgr.workerBaseURL).noAutocap()
          } label: { Text(L("Advanced: sync server")).font(.caption).foregroundColor(Color.secondary) }
          if mgr.needsReSignIn {
            Button { Task { await mgr.reSignIn() } } label: {
              Label(L("Sign in again (refresh)"), systemImage: "person.crop.circle.badge.checkmark")
            }
          }
          if let r = mgr.syncResult {
            Text(syncResultText(r)).font(.footnote).foregroundColor(Color.secondary)
          }
        }
      } header: { Text(L("Cloud Sync")) } footer: {
        Text(L("Your data is encrypted on this device before upload — the server only ever stores ciphertext."))
          .font(.caption2)
      }

      Section {
        Button(role: .destructive) { mgr.signOutAndWipeLocalEnvelope() } label: {
          Label(L("Remove encryption & cloud backup"), systemImage: "trash")
        }
        Text(L("Deletes this device's encryption key and disables cloud backup. Your health data on this device is NOT deleted — but you'll need your recovery phrase to restore a cloud backup. To just hide your data, use \"Sign out\" above."))
          .font(.caption).foregroundColor(Color.secondary)
      } header: { Text(L("Reset encryption")) }
    }
  }

  // MARK: recovery sheet (shown once)

  private func recoverySheet(_ phrase: String) -> some View {
    RecoveryPhraseSheetView(phrase: phrase) { mgr.confirmRecoverySaved() }
  }

  private func shortID(_ s: String) -> String { String(s.prefix(8)) + "…" }

  private func infoRow(_ label: String, _ value: String) -> some View {
    HStack { Text(label); Spacer(); Text(value).foregroundColor(Color.secondary) }
  }

  private func syncResultText(_ r: SyncResult) -> String {
    switch r {
    case .inSync:                    return L("Up to date.")
    case .pushed:                    return L("Uploaded your latest data.")
    case .pulled:                    return L("Downloaded the latest from the cloud.")
    case .conflictResolved(.local):  return L("Kept this device's newer copy.")
    case .conflictResolved(.remote): return L("Adopted the cloud's newer copy (local backed up).")
    case .needsRecoveryEnrollment:   return L("Enter your recovery phrase above to join this account's synced data.")
    case .failed(let m):             return m
    }
  }
}

/// The one-time recovery-phrase display, reused by Settings AND onboarding: the 12 words + a confirm gate.
struct RecoveryPhraseSheetView: View {
  let phrase: String
  let onConfirm: () -> Void
  var body: some View {
    let words = phrase.split(separator: " ").map(String.init)
    return NavigationView {
      Form {
        Section {
          Text(L("Write these 12 words down and keep them safe. They are the ONLY way to recover your data if you lose your devices. We cannot recover them for you."))
            .font(.footnote).foregroundColor(Color.secondary)
        }
        Section {
          LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading),
                              GridItem(.flexible(), alignment: .leading)], spacing: 10) {
            ForEach(Array(words.enumerated()), id: \.offset) { i, w in
              HStack(spacing: 6) {
                Text("\(i + 1).").foregroundColor(Color.secondary).font(.caption.monospaced())
                Text(w).font(.body.monospaced())
              }
            }
          }
        }
        Section {
          Button { onConfirm() } label: { Text(L("I've written it down")).frame(maxWidth: .infinity) }
            .buttonStyle(.borderedProminent)
        }
      }
      .navigationTitle(L("Your Recovery Phrase"))
    }
    .interactiveDismissDisabled(true)
  }
}

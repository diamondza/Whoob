// Separate DEMO app (bundle com.tata.whoopdemo) — always loads mock data so every chart/screen is populated
// on a real iPhone, WITHOUT touching the real WhoopLocal collector. No BLE/Health; pure UI preview on device.
import SwiftUI
import WhoopUI

@main
struct WhoopDemoApp: App {
  @StateObject private var ble = WhoopBLE()
  var body: some Scene {
    WindowGroup {
      RootView(ble: ble)
        .onAppear {
          #if DEBUG
          ble.loadMock()          // populate all metrics/graphs with demo data (does not start BLE)
          if ProcessInfo.processInfo.environment["TEST_ACTIVITY"] != nil &&
             ProcessInfo.processInfo.environment["WHOOP_FIREBASE_LAB_WRITE"] == "1" {   // dev lab-only: exercise Activity cascade to Firebase
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { ble.runActivityTest() }
          }
          #endif
        }
    }
  }
}

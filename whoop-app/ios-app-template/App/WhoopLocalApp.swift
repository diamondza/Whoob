// App entry point for the Xcode iOS app target. NOT built by SwiftPM (an @main App belongs in the app
// target, not a library). The reusable BLE + views live in the WhoopUI Swift package.
import SwiftUI
import WhoopUI

@main
struct WhoopLocalApp: App {
  // AppDelegate owns app launch so the CBCentralManager (created in start(), with a restore identifier)
  // exists even when iOS RELAUNCHES us into the background after terminating us overnight — that's what
  // makes BLE state restoration work. A view's .onAppear would never fire on a UI-less background launch.
  @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
  var body: some Scene {
    WindowGroup {
      RootView(ble: .shared)          // the same singleton the AppDelegate started
    }
  }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
  func application(_ application: UIApplication,
                   didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
    WhoopBLE.shared.start()           // create the central (with restore identifier) at launch, not in onAppear
    return true
  }
}

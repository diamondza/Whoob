import WidgetKit
import SwiftUI

/// Widget extension entry point. Hosts the workout Live Activity (Lock Screen + Dynamic Island). The main GenieMax app
/// starts/updates/ends the activity via ActivityKit; this extension only renders it.
@main
struct WhoopWidgetsBundle: WidgetBundle {
  var body: some Widget {
    if #available(iOS 16.1, *) {
      WorkoutLiveActivity()
    }
  }
}

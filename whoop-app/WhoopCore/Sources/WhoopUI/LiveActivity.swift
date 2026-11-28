#if os(iOS)
import ActivityKit
import Foundation
import WhoopCore

/// App-side control of the workout Live Activity (Lock Screen + Dynamic Island). The widget extension renders it; this
/// just starts / updates / ends it. iOS 16.2+ for the `content:` API (the app still runs on 16.0 — the activity simply
/// won't start below 16.2). Guarded so the macOS build + Demo compile without ActivityKit.
@available(iOS 16.2, *)
enum LiveActivityManager {
  private(set) static var current: Activity<WorkoutActivityAttributes>?
  static var isActive: Bool { current != nil }

  static func start(type: String, state: WorkoutActivityAttributes.ContentState) {
    guard ActivityAuthorizationInfo().areActivitiesEnabled, current == nil else { return }
    let attrs = WorkoutActivityAttributes(type: type)
    current = try? Activity.request(attributes: attrs, content: .init(state: state, staleDate: nil))
  }
  static func update(_ state: WorkoutActivityAttributes.ContentState) {
    guard let a = current else { return }
    Task { await a.update(.init(state: state, staleDate: nil)) }
  }
  static func end() {
    guard let a = current else { return }
    current = nil
    Task { await a.end(nil, dismissalPolicy: .immediate) }
  }
}
#endif

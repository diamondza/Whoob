import Foundation
#if os(iOS)
import UserNotifications
#endif

#if os(iOS)
/// Shows banners even while the app is in the FOREGROUND (e.g. the user moved to another tab) — without this, iOS
/// silently swallows local notifications when the app is open, so an arriving coach reply or alert would be missed.
final class NotifDelegate: NSObject, UNUserNotificationCenterDelegate {
  func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                              withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
    completionHandler([.banner, .sound, .list])
  }
  // Tapped a notification → route to the relevant screen (deep link).
  func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                              withCompletionHandler completionHandler: @escaping () -> Void) {
    let route = response.notification.request.content.userInfo["route"] as? String ?? "today"
    DispatchQueue.main.async { AppRouter.shared.handle(route) }
    completionHandler()
  }
}
#endif

/// U6 — local notifications (morning recovery, illness/under-recovery, sleep reminder).
/// iOS-only; no-ops on the macOS build so the cross-platform package still compiles. Verify on device.
public enum Notifier {
  #if os(iOS)
  private static let delegate = NotifDelegate()                 // strong ref (UNUserNotificationCenter.delegate is weak)
  #endif
  public static func configure() {
    #if os(iOS)
    UNUserNotificationCenter.current().delegate = delegate
    #endif
  }
  public static func requestAuth() {
    #if os(iOS)
    configure()
    UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    #endif
  }
  /// Are notifications allowed to alert? (false → the scheduled wake/bedtime alerts won't show; UI prompts to enable.)
  public static func isAuthorized(_ completion: @escaping (Bool) -> Void) {
    #if os(iOS)
    UNUserNotificationCenter.current().getNotificationSettings { s in
      DispatchQueue.main.async { completion(s.authorizationStatus == .authorized || s.authorizationStatus == .provisional || s.authorizationStatus == .ephemeral) }
    }
    #else
    completion(true)
    #endif
  }
  /// Deliver immediately (trigger nil). `id` dedups/replaces a pending one. `route` deep-links on tap
  /// ("coach" → Coach Chat · "stress" → Monitor · "trends" → Trends · else → Today).
  public static func fire(id: String, title: String, body: String, route: String = "today") {
    #if os(iOS)
    let c = UNMutableNotificationContent(); c.title = title; c.body = body; c.sound = .default
    c.userInfo = ["route": route]
    UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: c, trigger: nil))
    #endif
  }

  /// Interval-timer alerts (HIIT/run intervals). Pre-schedules one notification per upcoming round so they fire
  /// with sound even when the app is backgrounded/locked (the foreground 1 s timer adds the strap+phone haptic).
  /// `startElapsed` = seconds already elapsed in the session, so boundaries stay aligned after a mid-session change.
  private static let intervalCap = 40                            // well under iOS's 64-pending limit, leaves room for proactive pushes
  /// `rounds` = 1 for a single round (Once mode), or many for Repeat. `roundElapsed` = seconds already counted in
  /// the current round, so a mid-round (re)schedule stays aligned.
  public static func scheduleIntervals(everySec: Int, roundElapsed: Double, rounds: Int, label: String) {
    #if os(iOS)
    cancelIntervals()
    guard everySec > 0, rounds > 0 else { return }
    for k in 1...min(rounds, intervalCap) {
      let fireAt = Double(k * everySec) - roundElapsed
      guard fireAt > 0.5 else { continue }                       // already passed this boundary
      let c = UNMutableNotificationContent()
      c.title = label.isEmpty ? "Interval" : label
      c.body = rounds == 1 ? "Round complete — knock the strap to continue" : "Round \(k) — go!"
      c.sound = .default; c.userInfo = ["route": "activity"]
      let t = UNTimeIntervalNotificationTrigger(timeInterval: fireAt, repeats: false)
      UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "interval-\(k)", content: c, trigger: t))
    }
    #endif
  }
  public static func cancelIntervals() {
    #if os(iOS)
    UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: (1...intervalCap).map { "interval-\($0)" })
    #endif
  }

  // ── Smart-alarm FALLBACK (s#7 p14c) ── A daily local notification at the alarm time so the user is woken even when
  // the strap haptic doesn't: the native on-strap alarm (cmd66) is RE-derived + unverified and may silently no-op, and
  // the light-sleep early buzz is gated (needs the strap connected + the "asleep" night-buffer signal + recent motion).
  // A repeating CALENDAR trigger survives app-kills and disconnects — the one path that doesn't depend on BLE at wake.
  private static let alarmFallbackID = "smartalarm-fallback"
  public static func scheduleAlarm(minuteOfDay: Int) {
    #if os(iOS)
    cancelAlarm()
    var dc = DateComponents(); dc.hour = minuteOfDay / 60; dc.minute = minuteOfDay % 60
    let c = UNMutableNotificationContent()
    c.title = "Alarm"; c.body = "Time to wake up."; c.sound = .default; c.userInfo = ["route": "today"]
    let t = UNCalendarNotificationTrigger(dateMatching: dc, repeats: true)
    UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: alarmFallbackID, content: c, trigger: t))
    #endif
  }
  public static func cancelAlarm() {
    #if os(iOS)
    UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [alarmFallbackID])
    #endif
  }
  private static let bedtimeFallbackID = "bedtime-fallback"
  /// Daily phone-notification fallback for the bedtime reminder (the strap buzz is sent app-side when connected).
  public static func scheduleBedtime(minuteOfDay: Int) {
    #if os(iOS)
    cancelBedtime()
    var dc = DateComponents(); dc.hour = minuteOfDay / 60; dc.minute = minuteOfDay % 60
    let c = UNMutableNotificationContent()
    c.title = "Bedtime"; c.body = "Time to wind down for sleep."; c.sound = .default; c.userInfo = ["route": "today"]
    let t = UNCalendarNotificationTrigger(dateMatching: dc, repeats: true)
    UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: bedtimeFallbackID, content: c, trigger: t))
    #endif
  }
  public static func cancelBedtime() {
    #if os(iOS)
    UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [bedtimeFallbackID])
    #endif
  }
}

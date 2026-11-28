import ActivityKit
import WidgetKit
import SwiftUI
import AppIntents
import WhoopCore

/// The workout Live Activity UI — Lock Screen banner + Dynamic Island. Compact so it fits the Lock-Screen height
/// budget even with the interval row. The elapsed timer auto-counts free via `Text(timerInterval:)`; HR / calories /
/// the adaptive metric / interval come from the app's `update()`. Pause / Lap / End run in-process via App Intents.
@available(iOS 16.1, *)
struct WorkoutLiveActivity: Widget {
  var body: some WidgetConfiguration {
    ActivityConfiguration(for: WorkoutActivityAttributes.self) { context in
      LockScreenCard(type: context.attributes.type, s: context.state)
        .padding(.horizontal, 12).padding(.vertical, 9)
        .activityBackgroundTint(Color.black.opacity(0.55))
        .activitySystemActionForegroundColor(.white)
    } dynamicIsland: { context in
      let s = context.state
      return DynamicIsland {
        DynamicIslandExpandedRegion(.leading) {
          Label("\(s.hr)", systemImage: "heart.fill").foregroundStyle(zoneColor(s.waiting ? -1 : s.hrZone))
        }
        DynamicIslandExpandedRegion(.trailing) {
          Label("\(s.kcal)", systemImage: "flame.fill").foregroundStyle(.orange)
        }
        DynamicIslandExpandedRegion(.center) {
          VStack(spacing: 1) {
            Text(context.attributes.type).font(.caption.weight(.medium))
            clock(s).font(.title3.weight(.semibold)).monospacedDigit()
          }
        }
        DynamicIslandExpandedRegion(.bottom) {
          if #available(iOS 17.0, *) {
            HStack(spacing: 8) {
              if s.waiting {
                Button(intent: LapIntent()) { Label("Next round", systemImage: "play.fill").frame(maxWidth: .infinity) }.tint(.green)
              } else {
                Button(intent: TogglePauseIntent()) { Image(systemName: s.paused ? "play.fill" : "pause.fill") }.tint(.gray)
                Button(intent: LapIntent()) { Image(systemName: s.mode > 0 ? "forward.fill" : "flag.fill") }.tint(.green)
              }
              Button(intent: EndWorkoutIntent()) { Image(systemName: "stop.fill") }
                .tint(.red).accessibilityLabel("End workout now")
            }.buttonStyle(.bordered).controlSize(.small).font(.caption)
          } else if s.waiting {
            Label("Knock or tap to continue", systemImage: "hand.tap.fill").font(.caption2).foregroundStyle(.green)
          }
        }
      } compactLeading: {
        Image(systemName: "figure.run").foregroundStyle(.green)
      } compactTrailing: {
        Text("\(s.hr)").foregroundStyle(zoneColor(s.waiting ? -1 : s.hrZone)).monospacedDigit()
      } minimal: {
        Image(systemName: "heart.fill").foregroundStyle(zoneColor(s.waiting ? -1 : s.hrZone))
      }
    }
  }
}

/// HR zone → colour (Z1 gray … Z5 red); -1 = "recovering" during a Once rest (teal).
@available(iOS 16.1, *)
func zoneColor(_ z: Int) -> Color {
  switch z { case -1: return .teal; case 5: return .red; case 4: return .orange; case 3: return .green; case 2: return .blue; default: return .gray }
}
@available(iOS 16.1, *)
@ViewBuilder func clock(_ s: WorkoutActivityAttributes.ContentState) -> some View {
  if s.paused {
    let sec = max(0, Int(Date().timeIntervalSince(s.startedAt)))
    Text(String(format: "%d:%02d", sec / 60, sec % 60)).foregroundStyle(.secondary)
  } else {
    Text(timerInterval: s.startedAt...s.startedAt.addingTimeInterval(8 * 3600), countsDown: false)
      .multilineTextAlignment(.trailing).frame(width: 62, alignment: .trailing)
  }
}

@available(iOS 16.1, *)
struct LockScreenCard: View {
  let type: String
  let s: WorkoutActivityAttributes.ContentState
  var body: some View {
    VStack(alignment: .leading, spacing: 7) {
      HStack(spacing: 6) {
        Image(systemName: "figure.run").foregroundStyle(.green).font(.subheadline)
        Text(type).font(.subheadline.weight(.semibold)).foregroundStyle(.white)
        if s.round > 0 { roundBadge }
        Spacer()
        clock(s).font(.title3.weight(.semibold)).monospacedDigit().foregroundStyle(s.paused ? Color.secondary : Color.white)
      }
      HStack(spacing: 7) {
        metric("heart.fill", "\(s.hr)", s.waiting ? "recovering" : "bpm" + (s.hrZone > 0 ? " · Z\(s.hrZone)" : ""), zoneColor(s.waiting ? -1 : s.hrZone))
        metric("flame.fill", "\(s.kcal)", "kcal", .orange)
        metric(s.metricSymbol, s.metricText, s.metricLabel, .teal)
      }
      intervalRow
      buttonRow
    }
  }

  private var roundBadge: some View {
    HStack(spacing: 2) {
      if s.waiting { Image(systemName: "checkmark").font(.system(size: 8, weight: .bold)) }
      Text(s.waiting ? "R\(s.round)✓" : "R\(s.round)").font(.system(size: 10, weight: .semibold))
    }
    .padding(.horizontal, 5).padding(.vertical, 2)
    .background(Color.green, in: RoundedRectangle(cornerRadius: 5))
    .foregroundStyle(s.waiting ? .white : .black)
  }

  @ViewBuilder private var intervalRow: some View {
    if s.waiting {
      HStack(spacing: 5) {
        Image(systemName: "hand.tap.fill").foregroundStyle(.green).font(.caption2)
        Text("Knock the strap or tap to continue").font(.caption2).foregroundStyle(.green).lineLimit(1)
        Spacer()
      }
    } else if let st = s.roundStartedAt, let en = s.roundEndsAt {
      HStack(spacing: 8) {
        ProgressView(timerInterval: st...en, countsDown: false) { EmptyView() } currentValueLabel: { EmptyView() }.tint(.green)
        Text(timerInterval: Date()...en, countsDown: true).font(.system(size: 11, weight: .semibold)).monospacedDigit()
          .foregroundStyle(.green).frame(width: 36, alignment: .trailing)
      }
    }
  }

  @ViewBuilder private var buttonRow: some View {
    if #available(iOS 17.0, *) {
      HStack(spacing: 7) {
        if s.waiting {
          Button(intent: LapIntent()) {
            Label("Start next round", systemImage: "play.fill").font(.caption.weight(.semibold)).frame(maxWidth: .infinity)
          }.buttonStyle(.borderedProminent).tint(.green)
          Button(intent: EndWorkoutIntent()) { Image(systemName: "stop.fill") }
            .buttonStyle(.bordered).tint(.red).accessibilityLabel("End workout now")
        } else {
          Button(intent: TogglePauseIntent()) {
            Label(s.paused ? "Resume" : "Pause", systemImage: s.paused ? "play.fill" : "pause.fill").font(.caption.weight(.medium)).frame(maxWidth: .infinity)
          }.buttonStyle(.bordered).tint(s.paused ? .green : .gray)
          Button(intent: LapIntent()) {
            Label(s.mode > 0 ? "Next" : "Lap", systemImage: s.mode > 0 ? "forward.fill" : "flag.fill").font(.caption.weight(.medium)).frame(maxWidth: .infinity)
          }.buttonStyle(.bordered).tint(.green)
          Button(intent: EndWorkoutIntent()) {
            Label("End now", systemImage: "stop.fill").font(.caption.weight(.medium)).frame(maxWidth: .infinity)
          }.buttonStyle(.bordered).tint(.red)
        }
      }.controlSize(.small)
    }
  }

  private func metric(_ symbol: String, _ value: String, _ label: String, _ color: Color) -> some View {
    VStack(spacing: 1) {
      Image(systemName: symbol).foregroundStyle(color).font(.system(size: 13))
      Text(value).font(.subheadline.weight(.semibold)).monospacedDigit().foregroundStyle(.white)
      Text(label).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
    }
    .frame(maxWidth: .infinity).padding(.vertical, 5)
    .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
  }
}

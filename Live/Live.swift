import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

@main
struct Live: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: Listening.self) { c in
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    Bars(height: 22)
                    Text(c.state.status).font(.subheadline.weight(.semibold))
                    Text(c.attributes.since, style: .timer).font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    Stop()
                }
                if !c.state.text.isEmpty { Said(state: c.state, size: 21) }
            }
            .padding(18)
            .activityBackgroundTint(.paper)
        } dynamicIsland: { c in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack(spacing: 8) { Bars(height: 20); Text(c.state.status).font(.subheadline.weight(.semibold)).lineLimit(1) }
                        .padding(.leading, 6)
                }
                DynamicIslandExpandedRegion(.trailing) { Stop().padding(.trailing, 2) }
                DynamicIslandExpandedRegion(.bottom) {
                    if !c.state.text.isEmpty {
                        Said(state: c.state, size: 19).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 6)
                    }
                }
            } compactLeading: {
                Bars(height: 16)
            } compactTrailing: {
                Text(c.attributes.since, style: .timer).monospacedDigit().font(.caption2)
                    .multilineTextAlignment(.trailing).frame(maxWidth: 44)
            } minimal: {
                Bars(height: 14)
            }
            .keylineTint(.clay)
        }
    }
}

struct Said: View {
    let state: Listening.ContentState
    let size: CGFloat
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if !state.label.isEmpty { Text(state.label).font(.footnote.weight(.semibold)).foregroundStyle(Color.clay) }
            Text(state.text).font(.system(size: size, design: .serif)).lineLimit(3).minimumScaleFactor(0.85)
        }
        .privacySensitive()
    }
}

struct Stop: View {
    var body: some View {
        Button(intent: StopListening()) {
            Image(systemName: "stop.fill").font(.system(size: 13)).frame(width: 36, height: 36)
        }
        .buttonStyle(.plain)
        .background(.secondary.opacity(0.2), in: Circle())
        .accessibilityLabel("Stop listening")
    }
}

/// Murmur's mark
struct Bars: View {
    let height: CGFloat
    private let sizes: [CGFloat] = [0.3, 0.62, 1, 0.52, 0.26]
    var body: some View {
        HStack(spacing: height * 0.11) {
            ForEach(sizes.indices, id: \.self) { i in
                Capsule().fill(Color.clay).frame(width: height * 0.13, height: height * sizes[i])
            }
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }
}

extension Color {
    static let clay = Color(red: 0.86, green: 0.52, blue: 0.41)
    static let paper = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark
        ? UIColor(red: 0.106, green: 0.102, blue: 0.094, alpha: 1) : UIColor(red: 0.98, green: 0.973, blue: 0.957, alpha: 1) })
}

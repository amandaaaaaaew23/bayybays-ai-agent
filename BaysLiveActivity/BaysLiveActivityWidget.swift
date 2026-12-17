import SwiftUI
import WidgetKit
#if canImport(ActivityKit)
import ActivityKit

/// Logo bays.Ai: huruf b putih + titik biru di latar hitam.
struct BaysLogoMark: View {
    var size: CGFloat = 22
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                .fill(Color.black)
            HStack(alignment: .bottom, spacing: size * 0.04) {
                Text("b")
                    .font(.system(size: size * 0.72, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                Circle()
                    .fill(Color(red: 0.10, green: 0.55, blue: 1.0))
                    .frame(width: size * 0.18, height: size * 0.18)
                    .padding(.bottom, size * 0.14)
            }
        }
        .frame(width: size, height: size)
    }
}

struct BaysLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: BaysActivityAttributes.self) { context in
            // Lock Screen / banner
            HStack(spacing: 12) {
                BaysLogoMark(size: 38)
                VStack(alignment: .leading, spacing: 2) {
                    Text(context.attributes.taskTitle)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Text(context.state.status)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Text(context.attributes.modelLabel)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    if context.state.totalSteps > 0 {
                        Text("\(context.state.step)/\(context.state.totalSteps)")
                            .font(.caption.weight(.semibold).monospacedDigit())
                    }
                    Text(context.state.startedAt, style: .timer)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .padding(14)
            .activityBackgroundTint(Color.black.opacity(0.85))
            .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    BaysLogoMark(size: 30)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text(context.state.startedAt, style: .timer)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                DynamicIslandExpandedRegion(.center) {
                    VStack(spacing: 1) {
                        Text(context.attributes.taskTitle)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                        Text(context.attributes.modelLabel)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    HStack {
                        Image(systemName: context.state.isError ? "exclamationmark.triangle.fill"
                              : (context.state.isFinished ? "checkmark.circle.fill" : "waveform.path.ecg"))
                            .foregroundStyle(context.state.isError ? .red
                                             : (context.state.isFinished ? .green : .blue))
                        Text(context.state.status)
                            .font(.caption)
                            .lineLimit(1)
                        Spacer()
                        if context.state.totalSteps > 0 {
                            Text("Langkah \(context.state.step)/\(context.state.totalSteps)")
                                .font(.caption.weight(.semibold).monospacedDigit())
                        }
                    }
                }
            } compactLeading: {
                BaysLogoMark(size: 20)
            } compactTrailing: {
                if context.state.totalSteps > 0 {
                    Text("\(context.state.step)/\(context.state.totalSteps)")
                        .font(.caption2.weight(.semibold).monospacedDigit())
                } else {
                    Image(systemName: "waveform.path.ecg")
                        .foregroundStyle(.blue)
                }
            } minimal: {
                BaysLogoMark(size: 18)
            }
            .widgetURL(URL(string: "baysai://chat"))
            .keylineTint(.blue)
        }
    }
}

@main
struct BaysLiveActivityBundle: WidgetBundle {
    var body: some Widget {
        BaysLiveActivityWidget()
    }
}
#endif

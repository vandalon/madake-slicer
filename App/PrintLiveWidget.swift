import ActivityKit
import SwiftUI
import WidgetKit

@main
struct PrintLiveWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: PrintActivityAttributes.self) { context in
            VStack(alignment: .leading, spacing: 8) {
                LabeledContent {
                    if let progress = context.state.progress {
                        Text("\(progress)%").monospacedDigit()
                    }
                } label: {
                    Label(context.attributes.printer, systemImage: "square.stack.3d.up")
                        .font(.headline)
                }
                if let progress = context.state.progress {
                    ProgressView(value: Double(progress), total: 100).tint(.cyan)
                }
                HStack {
                    Text(context.isStale ? context.state.staleLabel : context.state.status)
                    Spacer()
                    if !context.isStale, let finishAt = context.state.finishAt {
                        Text(timerInterval: min(Date(), finishAt)...finishAt, countsDown: true)
                            .monospacedDigit()
                    }
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
            }
            .padding()
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Label(context.attributes.printer, systemImage: "square.stack.3d.up")
                        .font(.caption.weight(.semibold))
                }
                DynamicIslandExpandedRegion(.trailing) {
                    if let progress = context.state.progress {
                        Text("\(progress)%").font(.caption.monospacedDigit())
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 6) {
                        if let progress = context.state.progress {
                            ProgressView(value: Double(progress), total: 100).tint(.cyan)
                        }
                        Text(context.isStale ? context.state.staleLabel : context.state.status)
                            .font(.caption)
                    }
                }
            } compactLeading: {
                Image(systemName: "square.stack.3d.up")
            } compactTrailing: {
                if let progress = context.state.progress {
                    Text("\(progress)%").monospacedDigit().foregroundStyle(.cyan)
                }
            } minimal: {
                Image(systemName: "square.stack.3d.up")
            }
        }
    }
}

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
                        percentText(progress)
                    }
                } label: {
                    Label {
                        Text(context.attributes.printer)
                    } icon: {
                        printerIcon(size: 20)
                    }
                    .font(.headline)
                }
                if let progress = context.state.progress {
                    ProgressView(value: Double(progress), total: 100).tint(.cyan)
                }
                HStack {
                    Text(context.isStale ? context.state.staleLabel : context.state.status)
                    Spacer()
                    if !context.isStale, let finishAt = context.state.finishAt {
                        Countdown(finishAt: finishAt)
                    }
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
                printDetails(context)
            }
            .padding()
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Label {
                        Text(context.attributes.printer)
                            .lineLimit(1)
                    } icon: {
                        printerIcon(size: 16)
                    }
                    .font(.caption.weight(.semibold))
                    .padding(.leading, 12)
                    .padding(.top, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    if let progress = context.state.progress {
                        percentText(progress)
                            .font(.caption)
                            .padding(.trailing, 12)
                            .padding(.top, 4)
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 6) {
                        if let progress = context.state.progress {
                            ProgressView(value: Double(progress), total: 100).tint(.cyan)
                        }
                        Text(context.isStale ? context.state.staleLabel : context.state.status)
                            .font(.caption)
                        printDetails(context)
                    }
                    .padding(.horizontal, 14)
                    .padding(.bottom, 8)
                }
            } compactLeading: {
                printerIcon(size: 16)
                    .accessibilityLabel("Madake Slicer")
            } compactTrailing: {
                percentText(context.state.progress).foregroundStyle(.cyan)
            } minimal: {
                printerIcon(size: 16)
                    .accessibilityLabel("Madake Slicer")
            }
        }
    }

    private func percentText(_ progress: Int?) -> some View {
        ZStack(alignment: .trailing) {
            Text("100%").hidden().accessibilityHidden(true)
            if let progress { Text("\(progress)%").contentTransition(.identity) }
        }
        .monospacedDigit()
    }

    private struct Countdown: View {
        let finishAt: Date
        @ScaledMetric(relativeTo: .subheadline) private var width: CGFloat = 88

        var body: some View {
            Text(timerInterval: Date.distantPast...finishAt, countsDown: true)
                .monospacedDigit()
                .multilineTextAlignment(.trailing)
                .lineLimit(1)
                .frame(width: width, alignment: .trailing)
        }
    }

    @ViewBuilder
    private func printDetails(_ context: ActivityViewContext<PrintActivityAttributes>) -> some View {
        let finish = context.isStale ? nil : context.state.finishLabel
        if let layer = context.state.layerLabel {
            if let finish {
                ViewThatFits(in: .horizontal) {
                    HStack {
                        Text(layer).fixedSize()
                        Spacer(minLength: 8)
                        Text(finish).fixedSize()
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(layer)
                        Text(finish)
                    }
                }
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            } else {
                Text(layer).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
        } else if let finish {
            Text(finish).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        }
        if let reason = context.state.pauseReason, !context.isStale {
            Text(reason)
                .font(.caption)
                .lineLimit(2)
        }
    }

    private func printerIcon(size: CGFloat) -> some View {
        Image("PrinterTab")
            .renderingMode(.template)
            .resizable()
            .scaledToFit()
            .frame(width: size, height: size)
            .foregroundStyle(.cyan)
    }
}

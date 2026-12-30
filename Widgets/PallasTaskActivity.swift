import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

/// The Lock Screen and Dynamic Island views of a phone-control turn.
struct PallasTaskActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: PallasTaskAttributes.self) { context in
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "hand.tap.fill")
                    Text(verbatim: context.attributes.header).font(.subheadline.weight(.semibold))
                    Spacer(minLength: 4)
                    Text(verbatim: context.attributes.title).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
                if let names = context.state.watching { WatchingMark(names: names) }
                TaskStepView(state: context.state)
            }
            .padding(16)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Image(systemName: "hand.tap.fill").font(.title3).padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text(verbatim: context.attributes.title).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
                DynamicIslandExpandedRegion(.center) {
                    Text(verbatim: context.attributes.header).font(.subheadline.weight(.semibold)).lineLimit(1)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 8) {
                        if let names = context.state.watching { WatchingMark(names: names) }
                        TaskStepView(state: context.state)
                    }
                    .padding(.horizontal, 4)
                }
            } compactLeading: {
                HStack(spacing: 4) {
                    Image(systemName: "hand.tap.fill")
                    if context.state.watching != nil { Image(systemName: "eye.fill").foregroundStyle(.green) }
                }
            } compactTrailing: {
                if context.state.asking != nil {
                    Image(systemName: "questionmark.circle.fill").foregroundStyle(.orange)
                } else {
                    ProgressView(value: context.state.progress).progressViewStyle(.circular).frame(width: 18, height: 18)
                }
            } minimal: {
                // One glyph fits: a question waiting for an answer first, then that somebody watches.
                if context.state.asking != nil {
                    Image(systemName: "questionmark.circle.fill")
                } else if context.state.watching != nil {
                    Image(systemName: "eye.fill").foregroundStyle(.green)
                } else {
                    Image(systemName: "hand.tap.fill")
                }
            }
        }
    }
}

/// A computer gets this screen's pictures now: an eye and its name.
private struct WatchingMark: View {
    let names: String

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "eye.fill")
            Text(verbatim: names).lineLimit(1)
        }
        .font(.footnote.weight(.medium))
        .foregroundStyle(.green)
    }
}

/// The step and progress, or the question with 允许 / 不允许.
private struct TaskStepView: View {
    let state: PallasTaskAttributes.ContentState

    var body: some View {
        if let asking = state.asking, let token = state.token {
            VStack(alignment: .leading, spacing: 8) {
                Text(verbatim: asking).font(.body.weight(.medium)).lineLimit(2)
                HStack(spacing: 10) {
                    Button(intent: DenyStepIntent(token: token)) {
                        Text("不允许").frame(maxWidth: .infinity)
                    }
                    .tint(.gray)
                    Button(intent: AllowStepIntent(token: token)) {
                        Text("允许").frame(maxWidth: .infinity)
                    }
                    .tint(.blue)
                }
                .buttonStyle(.borderedProminent)
            }
        } else {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text(verbatim: state.step).font(.body).lineLimit(1)
                    Spacer(minLength: 4)
                }
                ProgressView(value: state.progress).tint(.blue)
            }
        }
    }
}

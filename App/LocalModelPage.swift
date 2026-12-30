import SwiftUI

// MARK: - 本机模型

/// 设置 › 模型 › 本机模型: the models this device can run itself, each downloaded, removed or retried here.
/// A downloaded model shows up in the model menu under 本机 (LocalModelChannel).
///
/// ```
///   ╭──────────────────────────────────────────╮
///   │ (□) Spark X2.6 4B          3.5 GB  [下载] │
///   │──────────────────────────────────────────│
///   │ (□) Spark X2.6 1.7B   已下载        [删除] │
///   ╰──────────────────────────────────────────╯
/// ```
struct LocalModelPage: View {
    @State private var removing: LocalModelSpec?
    private let models = LocalModels.shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                SettingsCard {
                    ForEach(Array(LocalModelSpec.all.enumerated()), id: \.element.id) { index, spec in
                        if index > 0 { SettingsDivider() }
                        row(spec).padding(.horizontal, 16)
                    }
                }
            }.padding(.horizontal, 16).padding(.top, 8)
        }
        .settingsPage(String(localized: "本机模型")).navigationBarTitleDisplayMode(.large)
        .confirmationDialog(removing.map { String(localized: "删除「\($0.name)」？") } ?? "", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible) {
            Button("删除", role: .destructive) {
                if let spec = removing { Task { await models.delete(spec) } }
                removing = nil
            }
        }
    }

    private func size(_ spec: LocalModelSpec) -> String {
        ByteCountFormatter.string(fromByteCount: spec.bytes, countStyle: .file)
    }

    @ViewBuilder private func row(_ spec: LocalModelSpec) -> some View {
        let phase = models.phase(spec)
        HStack(spacing: 12) {
            SettingsIconDisc(symbol: "cpu")
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: spec.name).foregroundStyle(ChatColors.ink)
                if case .downloading(let fraction) = phase {
                    ProgressView(value: fraction).tint(ChatColors.ink).accessibilityIdentifier("localModelProgress-" + spec.id)
                }
            }
            Spacer(minLength: 8)
            switch phase {
            case .absent:
                Text(size(spec)).font(.subheadline).foregroundStyle(ChatColors.muted)
                action("下载", id: "download") { models.download(spec) }
            case .downloading(let fraction):
                Text(fraction.formatted(.percent.precision(.fractionLength(0)))).font(.subheadline.monospacedDigit())
                    .foregroundStyle(ChatColors.muted)
                action("取消", id: "cancel") { models.cancel(spec) }
            case .verifying:
                ProgressView().controlSize(.small)
                Text("正在校验").font(.subheadline).foregroundStyle(ChatColors.muted)
            case .ready:
                Text("已下载").font(.subheadline).foregroundStyle(ChatColors.muted)
                action("删除", id: "delete") { removing = spec }
            case .failed(let reason):
                Text(reason).font(.subheadline).foregroundStyle(SettingsStyle.warning).lineLimit(2)
                    .multilineTextAlignment(.trailing).accessibilityIdentifier("localModelError-" + spec.id)
                action("重试", id: "retry") { models.download(spec) }
            }
        }
        .padding(.vertical, 5).frame(minHeight: SettingsStyle.rowHeight)
        .accessibilityElement(children: .contain).accessibilityIdentifier("localModel-" + spec.id)
    }

    private func action(_ title: LocalizedStringKey, id: String, _ run: @escaping () -> Void) -> some View {
        Button(title, action: run)
            .font(.subheadline.weight(.medium)).buttonStyle(.bordered).buttonBorderShape(.capsule).tint(ChatColors.ink)
            .accessibilityIdentifier("localModel-" + id)
    }
}

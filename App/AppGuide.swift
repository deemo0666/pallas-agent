import Combine
import SwiftUI

/// 小教程: what to say to it, what it can use, and where things are. It comes up by itself once, in the first launch after
/// the one the setup was finished in; from then on it is in 设置 › 关于. What the model reads about the app is in
/// `AppGuidePrompts`.
enum AppGuide {
    static let seenKey = "appGuideSeen"
    /// Asked for in 设置 › 关于; the shell shows it.
    static let asked = PassthroughSubject<Void, Never>()

    static var seen: Bool { UserDefaults.standard.bool(forKey: seenKey) }

    /// Read once at launch: the setup itself ends with what to ask for.
    static let due: Bool = {
        return UserDefaults.standard.bool(forKey: Onboarding.doneKey) && !seen
    }()

    static func shown() { UserDefaults.standard.set(true, forKey: seenKey) }

    /// Things to say that work on this device as it is set up now.
    @MainActor static var examples: [(symbol: String, text: String)] {
        var all = Onboarding.firstTasks
        return all
    }

    /// A button of the main conversation, drawn as it is there, and what is behind it.
    struct Place: Identifiable {
        /// nil: Pallas's portrait.
        let symbol: String?
        let text: String
        var id: String { symbol ?? "portrait" }
    }

    @MainActor static var places: [Place] {
        var drawer = [String(localized: "对话列表"), String(localized: "资料库"), String(localized: "设置")]
        var all = [Place(symbol: "line.3.horizontal", text: drawer.formatted(.list(type: .and)))]
        all += [Place(symbol: "checklist", text: String(localized: "正在办的事和自动化")),
                Place(symbol: "plus", text: String(localized: "发图片和文件"))]
        if VoiceRecorder.supported { all.append(Place(symbol: "mic", text: String(localized: "语音输入"))) }
        return all + [Place(symbol: "hand.tap", text: String(localized: "长按消息：回复、复制、分享"))]
    }
}

struct AppGuideSheet: View {
    enum Step: Int, CaseIterable { case say, uses, places }

    let host: Harness?
    /// The page of one thing it can use.
    let ability: (Ability) -> AnyView
    /// Puts a sentence in the message field.
    let say: (String) -> Void
    let close: () -> Void
    @State private var step = Step.say

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                topBar
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(title).scaledFont(26, weight: .semibold).fixedSize(horizontal: false, vertical: true)
                            .padding(.top, 8).padding(.bottom, 14).accessibilityAddTraits(.isHeader)
                        content
                    }.frame(maxWidth: 520).frame(maxWidth: .infinity)
                }.scrollBounceBehavior(.basedOnSize).id(step).transition(.opacity)
                Button { step == .places ? close() : go(1) } label: {
                    Text(step == .places ? "知道了" : "下一步").font(.headline).foregroundStyle(ChatColors.onPrimary)
                        .frame(maxWidth: 520, minHeight: 50).background(ChatColors.primary, in: RoundedRectangle(cornerRadius: 16))
                        .contentShape(RoundedRectangle(cornerRadius: 16))
                }.buttonStyle(.pressable).padding(.top, 12).accessibilityIdentifier("guideNext")
            }
            .padding(.horizontal, 20).padding(.top, 14).padding(.bottom, 12)
            .foregroundStyle(ChatColors.ink)
            .background(ChatColors.page.ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
            .contentShape(Rectangle())
            .simultaneousGesture(DragGesture(minimumDistance: 24).onEnded { drag in
                let across = drag.translation.width
                if abs(across) > 60, abs(across) > 2 * abs(drag.translation.height) { go(across < 0 ? 1 : -1) }
            })
        }
        .presentationDetents([.fraction(0.76), .large]).presentationCornerRadius(28)
        .onAppear { AppGuide.shown() }
    }

    private var title: String {
        switch step {
        case .say: String(localized: "跟它说一句就行")
        case .uses: String(localized: "它能用什么")
        case .places: String(localized: "在哪里找")
        }
    }

    private func go(_ by: Int) {
        guard let next = Step(rawValue: step.rawValue + by) else { return }
        withAnimation(Motion.reduced ? nil : Motion.std(Motion.standard)) { step = next }
    }

    private var topBar: some View {
        HStack(spacing: 6) {
            ForEach(Step.allCases, id: \.self) { item in
                Capsule().fill(item.rawValue <= step.rawValue ? ChatColors.ink : ChatColors.line)
                    .frame(width: item == step ? 18 : 6, height: 6)
            }
            Spacer()
            Button(action: close) {
                Image(systemName: "xmark").font(.system(size: 15, weight: .semibold)).foregroundStyle(ChatColors.muted)
                    .frame(width: 32, height: 32).background(ChatColors.chip, in: Circle()).frame(width: 44, height: 44)
            }.buttonStyle(.pressable).accessibilityLabel("关闭").accessibilityIdentifier("guideClose")
        }.frame(height: 44)
    }

    @ViewBuilder private var content: some View {
        switch step {
        case .say:
            VStack(spacing: 8) {
                ForEach(Array(AppGuide.examples.enumerated()), id: \.offset) { index, item in
                    Button { FeatureUse.note("guide_say"); say(item.text) } label: {
                        row(item.text) {
                            Image(systemName: item.symbol).font(.system(size: 17)).foregroundStyle(ChatColors.tertiary)
                        }
                    }.buttonStyle(.pressable).accessibilityIdentifier("guideSay-\(index)")
                }
            }
        case .uses: AbilityRows(host: host, titled: false, page: ability)
        case .places:
            VStack(spacing: 8) {
                ForEach(AppGuide.places) { place in
                    row(place.text) {
                        if let symbol = place.symbol { Image(systemName: symbol).font(.system(size: 17)) }
                        else {
                        }
                    }.accessibilityElement(children: .combine)
                }
            }
        }
    }

    private func row(_ text: String, @ViewBuilder icon: () -> some View) -> some View {
        HStack(spacing: 12) {
            icon().frame(width: 30)
            Text(text).font(.body).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }.padding(.horizontal, 14).padding(.vertical, 6).frame(minHeight: 54)
            .background(ChatColors.chip, in: RoundedRectangle(cornerRadius: 16))
            .contentShape(RoundedRectangle(cornerRadius: 16))
    }
}

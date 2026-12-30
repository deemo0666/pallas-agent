import SwiftUI

/// The first launch: what Pallas does, a page for each, then the account that runs it, then the chat. How to
/// use it is 小教程's (`AppGuide`).
enum Onboarding {
    static let doneKey = "onboardingDone"
    /// Launch with `-onboardingPreview YES` to preview the flow.
    static var preview: Bool { UserDefaults.standard.bool(forKey: "onboardingPreview") }

    /// Where the person lands once the cover goes away.
    enum Outcome {
        /// The chat as it is.
        case chat
        /// The chat, with this sent as soon as a model answers.
        case ask(String)
    }

    @MainActor static var needed: Bool {
        shouldOffer(localEngine: EmbeddedEngine.enabled && UserDefaults.standard.bool(forKey: "embeddedHostSelected"))
    }

    @MainActor static func shouldOffer(localEngine: Bool, hasUsableModel: Bool = false) -> Bool {
        if preview { return true }
        let defaults = UserDefaults.standard
        guard localEngine, !defaults.bool(forKey: doneKey) else { return false }
        let claudeSignedIn = false
        let companySignedIn = false
        if hasUsableModel || ChatGPTAccount.shared.signedIn || claudeSignedIn || companySignedIn
            || DeepSeekAccount.shared.signedIn || !ThirdPartyProviders.load().isEmpty {
            defaults.set(true, forKey: doneKey)
            return false
        }
        return true
    }

    /// Things that work with nothing else set up: calendar, reminders, the web, a timed task.
    static var firstTasks: [(symbol: String, text: String)] {
        [("calendar", String(localized: "明天有什么安排")),
         ("bell", String(localized: "周五提醒我交房租")),
         ("magnifyingglass", String(localized: "今天有什么新闻")),
         ("alarm", String(localized: "每天早上八点提醒我看天气"))]
    }


}

struct OnboardingFlow: View {
    /// Only who is learning and where to begin: 教育专版 was just turned on, and the account is there already.
    var learnerOnly = false
    let finish: (Onboarding.Outcome) -> Void

    /// The numbers are what `-onboardingStep` takes.
    private enum Step: Int { case welcome = 0, model = 1, apps = 2, files = 3, devices = 4, calls = 5, learner = 6, start = 7, routine = 8 }
    private enum Route: Hashable { case deepSeek, ownKey, enterprise }

    private var steps: [Step] { Self.steps(learnerOnly: false) }
    private static func steps(learnerOnly: Bool) -> [Step] { [.welcome, .model] }

    init(learnerOnly: Bool = false, finish: @escaping (Onboarding.Outcome) -> Void) {
        self.learnerOnly = learnerOnly
        self.finish = finish
        // `-onboardingStep 2` on the command line opens a preview at that step.
        let steps = Self.steps(learnerOnly: learnerOnly), defaults = UserDefaults.standard
        let asked = defaults.object(forKey: "onboardingStep") == nil ? nil : Step(rawValue: defaults.integer(forKey: "onboardingStep"))
        _step = State(initialValue: asked.flatMap { steps.contains($0) ? $0 : nil } ?? steps[0])
    }

    @State private var step: Step
    @State private var path: [Route] = []
    @State private var issue: String?
    @ObservedObject private var chatGPT = ChatGPTAccount.shared
    @State private var claudeBusy = false
    @ObservedObject private var deepSeek = DeepSeekAccount.shared
    @AppStorage("thirdPartySaved") private var thirdPartySaved = 0

    var body: some View {
        NavigationStack(path: $path) {
            VStack(spacing: 0) {
                topBar
                GeometryReader { available in
                    ScrollView {
                        Group {
                            switch step {
                            case .welcome: welcome
                            case .model: model
                            case .apps, .calls, .files, .routine, .devices, .learner, .start: EmptyView()
                            }
                        }
                        .frame(maxWidth: 520, minHeight: available.size.height).frame(maxWidth: .infinity)
                    }.scrollBounceBehavior(.basedOnSize)
                }
                .id(step).transition(.opacity)
            }
            .padding(.horizontal, 24).padding(.bottom, 16)
            .foregroundStyle(ChatColors.ink)
            .background(ChatColors.page.ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: Route.self) { route in
                switch route {
                case .deepSeek: DeepSeekAccountPage()
                case .ownKey: DirectAccessPage(providerID: nil)
                case .enterprise: EmptyView()
                }
            }
        }
        .animation(Motion.reduced ? nil : Motion.std(Motion.standard), value: step)
        .onChange(of: deepSeek.signedIn) { _, signedIn in if signedIn, step == .model { modelReady() } }
        .onChange(of: thirdPartySaved) { _, _ in
            if step == .model, !ThirdPartyProviders.load().isEmpty { modelReady() }
        }
        .accessibilityAddTraits(.isModal)
    }

    // MARK: Steps

    private var topBar: some View {
        HStack(spacing: 6) {
            ForEach(steps, id: \.self) { item in
                Capsule().fill((steps.firstIndex(of: item) ?? 0) <= (steps.firstIndex(of: step) ?? 0) ? ChatColors.ink : ChatColors.line)
                    .frame(width: item == step ? 18 : 6, height: 6)
            }
            Spacer()
            if step == .model {
                Button("跳过") { finish(.chat) }
                    .font(.subheadline).foregroundStyle(ChatColors.muted)
                    .frame(minWidth: 44, minHeight: 44, alignment: .trailing)
                    .accessibilityIdentifier("onboardingSkip")
            }
        }
        .frame(minHeight: 44).accessibilityElement(children: .contain)
    }

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 0) {
            Spacer()
            // The same portrait the chat greets with next.
            PallasAvatar(size: 64).padding(.bottom, 22)
            Text("你手机里的私人助理").scaledFont(30, weight: .semibold)
            Text("替你查、替你记，随时把事办了").font(.body).foregroundStyle(ChatColors.secondary).padding(.top, 8)
            Spacer()
            primary("开始", id: "onboardingStart") { step = .model }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private var model: some View {
        VStack(alignment: .leading, spacing: 10) {
            title("用哪个账号让它开动")
            choice("用 ChatGPT 登录", symbol: "sparkles", recommended: !invited, busy: chatGPT.busy, id: "onboardingChatGPT") {
                Task { await signInWithChatGPT() }
            }
            if AppleCloudModel.state == .ready {
                choice("直接用 Apple 云端模型", symbol: "cloud", id: "onboardingAppleCloud") {
                    AppleCloudChannel.pendingActivation = true
                    modelReady()
                }
            }
            choice("登录 DeepSeek 账号", symbol: "person.crop.circle", id: "onboardingDeepSeek") { path.append(.deepSeek) }
            choice("使用自己的 API Key", symbol: "key", id: "onboardingOwnKey") { path.append(.ownKey) }
            if let issue {
                Text(issue).font(.callout).foregroundStyle(SettingsStyle.warning).padding(.top, 4)
                    .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("onboardingIssue")
            }
            Spacer()
        }.disabled(chatGPT.busy || claudeBusy)
    }



    // MARK: Pieces

    private func task(_ symbol: String, _ text: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: symbol).font(.system(size: 17)).foregroundStyle(ChatColors.tertiary).frame(width: 26)
                Text(text).font(.body).multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }.padding(.horizontal, 16).frame(minHeight: 54)
                .background(ChatColors.chip, in: RoundedRectangle(cornerRadius: 16))
                .contentShape(RoundedRectangle(cornerRadius: 16))
        }.buttonStyle(.pressable).accessibilityIdentifier(id)
    }

    private var ownWords: some View {
        Button("我自己来说") { finish(.chat) }
            .font(.subheadline).foregroundStyle(ChatColors.muted)
            .frame(maxWidth: .infinity, minHeight: 44).accessibilityIdentifier("onboardingOwnWords")
    }

    /// Whether 填邀请码 stands first, and is the one that is recommended.
    private var invited: Bool {
        false
    }

    private func title(_ text: LocalizedStringKey) -> some View {
        Text(text).scaledFont(26, weight: .semibold).fixedSize(horizontal: false, vertical: true)
            .padding(.top, 20).padding(.bottom, 14)
    }

    private func primary(_ text: LocalizedStringKey, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(text).font(.headline).foregroundStyle(ChatColors.onPrimary)
                .frame(maxWidth: .infinity, minHeight: 50)
                .background(ChatColors.primary, in: RoundedRectangle(cornerRadius: 16))
                .contentShape(RoundedRectangle(cornerRadius: 16))
        }.buttonStyle(.pressable).accessibilityIdentifier(id)
    }

    private func choice(_ text: LocalizedStringKey, symbol: String, recommended: Bool = false, busy: Bool = false,
                        id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: symbol).font(.system(size: 18)).foregroundStyle(ChatColors.tertiary).frame(width: 26)
                Text(text).font(.body.weight(recommended ? .semibold : .regular))
                Spacer(minLength: 8)
                if busy {
                    ProgressView().controlSize(.small)
                } else if recommended {
                    Text("推荐").font(.caption.weight(.semibold)).foregroundStyle(recommendedTint)
                        .padding(.horizontal, 9).padding(.vertical, 2).frame(minHeight: 24)
                        .background(recommendedTint.opacity(0.12), in: Capsule())
                }
            }.padding(.horizontal, 16).frame(minHeight: 60)
                .background(ChatColors.chip, in: RoundedRectangle(cornerRadius: 16))
                .overlay { if recommended { RoundedRectangle(cornerRadius: 16).strokeBorder(recommendedTint, lineWidth: 1.5) } }
                .contentShape(RoundedRectangle(cornerRadius: 16))
        }.buttonStyle(.pressable).accessibilityIdentifier(id)
    }

    private var recommendedTint: Color {
        .accentColor
    }

    // MARK: Actions

    private func signInWithChatGPT() async {
        issue = nil
        issue = await chatGPT.signIn()
        guard chatGPT.signedIn else { return }
        // The step itself said which account answers: no alert about it afterwards.
        chatGPT.welcome = false
        modelReady()
    }


    /// An account or a key is in.
    private func modelReady() {
        path.removeAll()
        issue = nil
        finish(.chat)
    }
}

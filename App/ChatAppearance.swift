import SwiftUI

// MARK: - 外观

/// A card on a settings page: rows sit flush, 16 in from its edges.
struct ThemeCard<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0, content: content)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(ChatColors.chip, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    }
}

/// The name under a choice: the accent and heavier when chosen.
struct ThemeCaption: View {
    let text: String
    let selected: Bool

    init(_ text: String, selected: Bool) { self.text = text; self.selected = selected }

    var body: some View {
        Text(text).font(.caption.weight(selected ? .semibold : .medium))
            .foregroundStyle(selected ? AnyShapeStyle(.tint) : AnyShapeStyle(ChatColors.muted))
            .lineLimit(1).minimumScaleFactor(0.7)
    }
}

struct ThemeSettings: View {
    var embedded = false
    @AppStorage("appearance") private var appearance = 0
    @AppStorage("accentPalette") private var palette = AccentPalette.graphite
    @AppStorage("accentHue") private var hue = 0.58
    @AppStorage("accentChroma") private var chroma = AccentPalette.trackChroma
    @AppStorage("chatTypeSize") private var typeSize = ChatTypeSize.standard
    @AppStorage("collapseChatSteps") private var collapseSteps = true

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if embedded {
                    Text("外观").font(.title.weight(.bold)).padding(.horizontal, 4)
                        .accessibilityAddTraits(.isHeader)
                }
                ThemeCard {
                    VStack(spacing: 12) {
                        ThemeChatPreview(font: typeSize.font)
                        SettingsSegmented(options: [(0, String(localized: "跟随系统")), (1, String(localized: "浅色")), (2, String(localized: "深色"))],
                                          selection: $appearance, expand: true)
                            .accessibilityElement(children: .contain).accessibilityIdentifier("themeMode")
                    }.padding(14)
                }
                ThemeCard {
                    ThemePalettePicker(palette: $palette, hue: hue, chroma: chroma)
                    if palette == .custom {
                        ThemeCustomAccent(hue: $hue, chroma: $chroma)
                            .transition(.opacity.combined(with: .move(edge: .top)))
                    }
                }
                ThemeCard {
                    SettingsSegmentedRow(symbol: "text", title: String(localized: "对话字号"),
                                         options: ChatTypeSize.allCases.map { ($0, $0.rawValue.localized) }, selection: $typeSize)
                        .padding(.horizontal, 16).padding(.vertical, 7)
                        .accessibilityElement(children: .contain).accessibilityIdentifier("chatFontSize")
                    SettingsDivider()
                    SettingsToggleRow(symbol: "fold", title: String(localized: "完成后收起过程"), isOn: $collapseSteps).padding(.horizontal, 16)
                }
            }.padding(.horizontal, 16).padding(.top, 6).padding(.bottom, 32)
        }
        .tint(palette.color(hue: hue, chroma: chroma))
        .modifier(ThemeSettingsChrome(embedded: embedded))
    }
}

private struct ThemeSettingsChrome: ViewModifier {
    let embedded: Bool
    func body(content: Content) -> some View {
        if embedded {
            content.foregroundStyle(ChatColors.ink).background(ChatColors.page.ignoresSafeArea())
        } else {
            content.settingsPage(String(localized: "外观")).navigationBarTitleDisplayMode(.large)
        }
    }
}

/// The chat in miniature: its page, the person's bubble in the chosen colour, a reply in Pallas's.
struct ThemeChatPreview: View {
    let font: Font

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("下午三点取快递").padding(.horizontal, 11).padding(.vertical, 6)
                .background(ChatColors.user.opacity(0.9), in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                .frame(maxWidth: .infinity, alignment: .trailing)
            Text("好的，已经加到周五清单。").padding(.horizontal, 11).padding(.vertical, 6)
                .background(ChatColors.said, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
        }
        .font(font).foregroundStyle(ChatColors.ink)
        .padding(12).frame(maxWidth: .infinity, minHeight: 104)
        .background(ChatColors.chat, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(ChatColors.line, lineWidth: 0.5) }
        .accessibilityHidden(true)
    }
}

// MARK: 配色

/// One row: six presets + 自定义 (a hue wheel). Each disc is the accent in the current brightness;
/// the chosen one gets a ring of its own colour.
struct ThemePalettePicker: View {
    @Binding var palette: AccentPalette
    let hue: Double
    let chroma: Double
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var size
    @ScaledMetric(relativeTo: .caption) private var named: CGFloat = 53

    var body: some View {
        // Large text: fewer in a row, so each still has its name.
        LazyVGrid(columns: [GridItem(.adaptive(minimum: size.isAccessibilitySize ? named : 53), spacing: 4)], alignment: .center, spacing: 10) {
            ForEach(AccentPalette.allCases, id: \.self) { value in
                swatch(value)
            }
        }.padding(.horizontal, 12.5).padding(.vertical, 16)
    }

    private func swatch(_ value: AccentPalette) -> some View {
        let dark = scheme == .dark
        let selected = palette == value
        let color = value.tones(dark: dark, hue: hue, chroma: chroma).seed.color
        return Button {
            withAnimation(Motion.std(Motion.standard)) { palette = value }
        } label: {
            VStack(spacing: 8) {
                ZStack {
                    Circle().strokeBorder(color, lineWidth: 2).opacity(selected ? 1 : 0)
                    if value == .custom {
                        Circle().fill(AngularGradient(colors: AccentPalette.wheel(dark: dark), center: .center)).frame(width: 30, height: 30)
                        Circle().fill(ChatColors.chip).frame(width: 18.6, height: 18.6)
                        Circle().fill(color).frame(width: 13.2, height: 13.2)
                    } else {
                        Circle().fill(color).frame(width: 30, height: 30)
                    }
                    Circle().strokeBorder(ChatColors.ink.opacity(0.08), lineWidth: 0.5).frame(width: 30, height: 30)
                }.frame(width: 39, height: 39)
                ThemeCaption(value.rawValue.localized, selected: selected)
            }.frame(maxWidth: .infinity).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel(String(localized: "配色：") + value.rawValue.localized)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .animation(Motion.std(Motion.quick), value: selected)
    }
}

/// 自定义: a hue track and six suggestions, both drawn in guarded colours.
struct ThemeCustomAccent: View {
    @Binding var hue: Double
    @Binding var chroma: Double
    @Environment(\.colorScheme) private var scheme
    @State private var dragging: Double?
    @State private var sent = Date.distantPast

    var body: some View {
        VStack(spacing: 14) {
            track
            HStack(spacing: 0) {
                ForEach(AccentPalette.suggestions.indices, id: \.self) { index in
                    let (degrees, value, name) = AccentPalette.suggestions[index]
                    if index > 0 { Spacer(minLength: 0) }
                    chip(degrees, value, name)
                }
            }
        }.padding(.horizontal, 16).padding(.bottom, 16)
    }

    private var degrees: Double { dragging ?? hue * 360 }

    private var track: some View {
        let dark = scheme == .dark
        let current = AccentPalette.derived(hue: degrees, chroma: AccentPalette.trackChroma, dark: dark).seed.color
        return GeometryReader { proxy in
            let width = proxy.size.width
            let x = 13 + min(max(degrees / 360, 0), 1) * (width - 26)
            ZStack(alignment: .topLeading) {
                Capsule().fill(LinearGradient(colors: AccentPalette.wheel(dark: dark), startPoint: .leading, endPoint: .trailing))
                    .frame(width: max(0, width - 14), height: 12).position(x: width / 2, y: 18)
                ZStack {
                    Circle().fill(dark ? ChatColors.ink : Color.white).shadow(color: .black.opacity(0.22), radius: 3, y: 1)
                    Circle().fill(current).padding(4)
                }.frame(width: 26, height: 26).position(x: x, y: 18)
            }.frame(width: width, height: 36).contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                set(value.location.x, width: width, end: false)
            }.onEnded { value in
                set(value.location.x, width: width, end: true)
            })
        }.frame(height: 36)
        .accessibilityElement()
        .accessibilityLabel("色相")
        .accessibilityValue("\(Int(degrees.rounded()))°")
        .accessibilityAdjustableAction { direction in
            let step = direction == .increment ? 15.0 : -15
            commit(((hue * 360 + step).truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360))
        }
    }

    private func set(_ x: CGFloat, width: CGFloat, end: Bool) {
        let value = min(max((x - 13) / max(1, width - 26), 0), 1) * 360
        dragging = end ? nil : value
        let now = Date()
        if end || now.timeIntervalSince(sent) > 0.1 {
            sent = now
            commit(value)
        }
    }

    private func commit(_ degrees: Double, chroma value: Double = AccentPalette.trackChroma) {
        var next = degrees / 360
        // Only the chroma changing still has to reach views that watch the hue.
        if abs(next - hue) < 1e-9 && value != chroma { next += 1e-7 }
        chroma = value
        hue = next
    }

    private func chip(_ degrees: Double, _ value: Double, _ name: String) -> some View {
        let color = AccentPalette.derived(hue: degrees, chroma: value, dark: scheme == .dark).seed.color
        let selected = abs(hue * 360 - degrees) < 0.01 && abs(chroma - value) < 0.0001
        return Button { commit(degrees, chroma: value) } label: {
            ZStack {
                Circle().stroke(color, lineWidth: 2).frame(width: 29, height: 29).opacity(selected ? 1 : 0)
                Circle().fill(color).frame(width: 22, height: 22)
                Circle().strokeBorder(ChatColors.ink.opacity(0.08), lineWidth: 0.5).frame(width: 22, height: 22)
            }.frame(width: 36, height: 36).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel(name).accessibilityAddTraits(selected ? .isSelected : [])
    }
}

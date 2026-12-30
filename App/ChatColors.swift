import SwiftUI

enum ChatColors {
    static func adaptive(_ light: UInt32, _ dark: UInt32, lightAlpha: CGFloat = 1, darkAlpha: CGFloat = 1) -> Color {
        func components(_ isDark: Bool) -> (CGFloat, CGFloat, CGFloat, CGFloat) {
            let rgb = isDark ? dark : light
            return (CGFloat((rgb >> 16) & 255) / 255, CGFloat((rgb >> 8) & 255) / 255,
                    CGFloat(rgb & 255) / 255, isDark ? darkAlpha : lightAlpha)
        }
        return Color(uiColor: UIColor { style in
            let (r, g, b, a) = components(style.userInterfaceStyle == .dark)
            return UIColor(red: r, green: g, blue: b, alpha: a)
        })
    }
    static let ink = adaptive(0x202633, 0xe1e5ec)
    static let muted = adaptive(0x586273, 0xa4acba)
    /// 过程行的标签（思考、工具动词）：比正文安静一档。
    static let secondary = adaptive(0x4f5562, 0xb6bbc5)
    /// 过程行的细节（命令、路径、思考预览和实时窗口）：再安静一档。
    static let tertiary = adaptive(0x646974, 0x9a9ea9)
    /// 行内代码和代码块的底与边。
    static let codeWell = adaptive(0xe7e5e0, 0x171614)
    static let codeWellBorder = adaptive(0xd9d7d1, 0x34322f)
    /// 卡片：页面底上亮一档的面，列表的行、设置的卡、对话里的卡都用它。
    static let chip = adaptive(0xffffff, 0x2e2d2b)
    /// 你说的话的气泡：跟「设置 › 外观」里选的颜色走。
    static var user: Color { ThemeColors.shared.bubble }
    static let line = adaptive(0xd3d0c9, 0x504e4a).opacity(0.65)
    /// Text on a filled accent: the accents are dark in light mode and light in dark mode.
    static let onAccent = adaptive(0xffffff, 0x1c2029)
    /// 主操作（新对话、发送、选中的筛选、完成）：始终是墨色，不随主题配色变。
    static let primary = adaptive(0x202633, 0xe1e5ec)
    static let onPrimary = adaptive(0xffffff, 0x1c2029)
    /// 对话和房间以外所有页面的底，弹出页也是，只有这一种：深色和 `chat` 同色，浅色深一点，白卡片才看得出来。
    /// 列表和表单用 `SettingsList`、`SettingsForm`，它们自带这个底和卡片色。
    static let page = adaptive(0xf3f2ef, 0x1f1e1d)
    /// 气泡里嵌的一块（代码、表格、图表、图片的位置）：浅色是白的，深色往下凹。卡片色在深色气泡上看不出来。
    static let well = adaptive(0xffffff, 0x1f1e1d)
    /// 淡淡一层灰（图标底、次要按钮、标题条），调低不透明度用。文字的灰偏蓝，不拿来铺底。
    static let wash = adaptive(0x67645c, 0xb2aea5)
    /// 行内图标的底。
    static let tile = adaptive(0xeeede9, 0x3c3b38)
    /// 对话和房间的底、Pallas 的气泡：暖白，不带蓝。
    static let chat = adaptive(0xfafaf9, 0x1f1e1d)
    static let said = adaptive(0xf0efec, 0x2c2b29)
    /// 侧栏：垫在对话那张卡片下面，深一档；浮在它上面的按钮。
    static let sidebar = adaptive(0xecebe7, 0x141413)
    static let raised = adaptive(0xf7f6f3, 0x2a2927)
    /// 输入框：对话的底上最亮的一块。
    static let field = adaptive(0xffffff, 0x2c2b29)
    /// 无痕旁聊's page: a muted violet, so it is plain at a glance that this one is not kept.
    static let incognito = adaptive(0xe6e2ee, 0x221d29)
    /// 选中行的底：正文色 8%（深色 10%）。
    static let selected = adaptive(0x202633, 0xe1e5ec, lightAlpha: 0.08, darkAlpha: 0.1)
    /// 分段控件的灰底和选中段。
    static let segmentWell = adaptive(0x67645c, 0xb2aea5, lightAlpha: 0.10, darkAlpha: 0.14)
    static let segmentOn = adaptive(0xffffff, 0x4b4a46)
}

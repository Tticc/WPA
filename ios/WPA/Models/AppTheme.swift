import SwiftUI
import UIKit

/// 3+A 主题色体系：海盐青柠淡底 + 纯净极简黑字（阅读界面仍独立使用 ReaderTheme 护眼模式）
enum AppTheme {
    static let resumeAction = Color(uiColor: .systemBlue)

    // MARK: - 颜色工具

    private static func dynamicColor(_ uiColor: UIColor) -> Color {
        Color(uiColor: uiColor)
    }

    private static func dynamicUIColor(light: UIColor, dark: UIColor) -> UIColor {
        UIColor { trait in
            trait.userInterfaceStyle == .dark ? dark : light
        }
    }

    /// UIKit 动态语义色（单一事实来源，供 UITextView / TextKit 1 等原生控件直接消费）
    enum UI {
        static let cardBorder = dynamicUIColor(
            light: UIColor(red: 0.867, green: 0.941, blue: 0.949, alpha: 1.0),
            dark: UIColor(white: 1.0, alpha: 0.10)
        )
        static let lemonBadgeBackground = dynamicUIColor(
            light: UIColor(red: 0.996, green: 0.965, blue: 0.847, alpha: 1.0),
            dark: UIColor(red: 0.243, green: 0.216, blue: 0.125, alpha: 1.0)
        )
        static let unselectedFill = dynamicUIColor(
            light: UIColor(red: 0.945, green: 0.976, blue: 0.980, alpha: 1.0),
            dark: UIColor(white: 1.0, alpha: 0.07)
        )
        static let primaryText = dynamicUIColor(
            light: UIColor(red: 0.067, green: 0.094, blue: 0.153, alpha: 1.0),
            dark: UIColor(red: 0.953, green: 0.957, blue: 0.965, alpha: 1.0)
        )
        static let secondaryText = dynamicUIColor(
            light: UIColor(red: 0.420, green: 0.447, blue: 0.502, alpha: 1.0),
            dark: UIColor(red: 0.612, green: 0.639, blue: 0.686, alpha: 1.0)
        )
        static let toggleTint = dynamicUIColor(
            light: UIColor(red: 0.361, green: 0.733, blue: 0.773, alpha: 1.0),
            dark: UIColor(red: 0.361, green: 0.761, blue: 0.800, alpha: 1.0)
        )
        static let positiveText = dynamicUIColor(
            light: UIColor(red: 0.110, green: 0.486, blue: 0.463, alpha: 1.0),
            dark: UIColor(red: 0.431, green: 0.824, blue: 0.796, alpha: 1.0)
        )
    }

    private static func dynamicColor(light: UIColor, dark: UIColor) -> Color {
        dynamicColor(dynamicUIColor(light: light, dark: dark))
    }

    // MARK: - 页面与卡片表面

    /// 海盐底色：#F4FBFC（暗色兜底 #0F171A）
    static let pageBackground = dynamicColor(
        light: UIColor(red: 0.957, green: 0.984, blue: 0.988, alpha: 1.0),
        dark: UIColor(red: 0.059, green: 0.090, blue: 0.102, alpha: 1.0)
    )

    /// 卡片表面：透亮白卡 rgba(255,255,255,0.88)
    static let cardBackground = dynamicColor(
        light: UIColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.88),
        dark: UIColor(red: 0.118, green: 0.157, blue: 0.173, alpha: 0.90)
    )

    /// 卡片描边：#DDF0F2
    static let cardBorder = dynamicColor(UI.cardBorder)

    /// 底部栏/导航条磨砂底
    static let barGlassBackground = dynamicColor(
        light: UIColor(red: 0.980, green: 0.996, blue: 0.998, alpha: 0.90),
        dark: UIColor(red: 0.078, green: 0.114, blue: 0.129, alpha: 0.92)
    )

    // MARK: - 浅底柔化控件（Soft Tinted）

    /// 主选中胶囊 / 主操作按钮浅底：#E4F5F7
    static let softPillBackground = dynamicColor(
        light: UIColor(red: 0.894, green: 0.961, blue: 0.969, alpha: 1.0),
        dark: UIColor(red: 0.110, green: 0.243, blue: 0.267, alpha: 1.0)
    )

    /// 浅青选中边框：#1F96A6 @ 22%
    static let softPillBorder = dynamicColor(
        light: UIColor(red: 0.122, green: 0.588, blue: 0.651, alpha: 0.22),
        dark: UIColor(red: 0.300, green: 0.780, blue: 0.820, alpha: 0.32)
    )

    /// 淡柠黄辅助徽章底（TOEFL / 本机章数 / 已完结等）：#FEF6D8
    static let lemonBadgeBackground = dynamicColor(UI.lemonBadgeBackground)

    /// 未选中按钮底色
    static let unselectedFill = dynamicColor(UI.unselectedFill)

    // MARK: - 纯净极简黑字（方案 A）

    /// 主文字 / 链接 / 选中文字：#111827
    static let primaryText = dynamicColor(UI.primaryText)

    /// 次级辅助文字：#6B7280
    static let secondaryText = dynamicColor(UI.secondaryText)

    /// 徽章文字：#374151
    static let badgeText = dynamicColor(
        light: UIColor(red: 0.216, green: 0.255, blue: 0.318, alpha: 1.0),
        dark: UIColor(red: 0.898, green: 0.906, blue: 0.922, alpha: 1.0)
    )

    // MARK: - 微点缀与开关

    /// 柔和海盐青（开关 / 在线圆点 / 成功提示）：#5CBBC5
    static let toggleTint = dynamicColor(UI.toggleTint)

    /// 状态成功文字（深青绿，不刺眼）：#1C7C76
    static let positiveText = dynamicColor(UI.positiveText)

    /// 阅读界面（ReaderView / TOCView / 双语阅读态）保留原护眼强调色 #B27E4C
    static let readerAccent = Color(red: 0.698, green: 0.494, blue: 0.298)

    // MARK: - Apple HIG 统一 Design Tokens（参见根目录 DESIGN.md）

    /// 4pt 原子网格 / 8pt 主节奏网格间距刻度
    enum Spacing {
        static let xxs: CGFloat = 4
        static let xs: CGFloat = 8
        static let sm: CGFloat = 12
        static let md: CGFloat = 16
        static let lg: CGFloat = 20
        static let xl: CGFloat = 24
        static let xxl: CGFloat = 32
        static let xxxl: CGFloat = 48
    }

    /// 几何同心圆角刻度（R_outer ≈ R_inner + Padding）
    enum Radius {
        static let xs: CGFloat = 6
        static let sm: CGFloat = 10
        static let md: CGFloat = 12
        static let lg: CGFloat = 16
        static let xl: CGFloat = 20
    }

    /// Apple HIG 触控热区与控件标准尺寸刻度
    enum ControlSize {
        static let compact: CGFloat = 36
        static let regular: CGFloat = 40
        static let touchTarget: CGFloat = 44
        static let heroIcon: CGFloat = 56
    }

    /// 可读行宽与聚焦容器上限（Readable Content Guides）
    enum Layout {
        static let readableMaxWidth: CGFloat = 720
        static let narrowCardMaxWidth: CGFloat = 420
    }
}

/// 海盐青柠极淡弥散背景
struct SeaSaltBackgroundView: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack {
            AppTheme.pageBackground

            if colorScheme == .light {
                // 左上极淡海盐天青光晕
                RadialGradient(
                    colors: [
                        Color(red: 0.545, green: 0.878, blue: 0.902).opacity(0.24),
                        .clear
                    ],
                    center: UnitPoint(x: 0.16, y: 0.08),
                    startRadius: 10,
                    endRadius: 340
                )

                // 右上极淡奶油柠檬光晕
                RadialGradient(
                    colors: [
                        Color(red: 0.996, green: 0.941, blue: 0.686).opacity(0.30),
                        .clear
                    ],
                    center: UnitPoint(x: 0.86, y: 0.20),
                    startRadius: 10,
                    endRadius: 300
                )
            } else {
                RadialGradient(
                    colors: [
                        Color(red: 0.15, green: 0.42, blue: 0.46).opacity(0.22),
                        .clear
                    ],
                    center: UnitPoint(x: 0.18, y: 0.10),
                    startRadius: 10,
                    endRadius: 320
                )
            }
        }
        .ignoresSafeArea()
    }
}

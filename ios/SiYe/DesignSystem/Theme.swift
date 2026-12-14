// 四野 iOS —— 设计系统。
//
// 与桌面端 `webui/src/store/themeStore.ts` 对齐：8 种主题色只管色相，
// 深浅（浅色 / 深色 / 跟随系统）是独立开关，两者相乘。
//
// 为什么不直接用系统 AccentColor 了事：四野的「湛蓝 → 石墨 → 松绿 → …」
// 是桌面端已经定型的产品特征，移动端换一套会让用户觉得两个平台不是同一个东西。
// 但配色实现用 SwiftUI 的 `Color(red:green:blue:)` 而不是 Assets 目录里的
// 命名颜色，是为了**运行时可切换** —— 命名颜色在运行时换主题需要额外重载。

import SwiftUI
import UIKit
import SiYeCore

// MARK: - 主题色

/// 8 种主题色。`key` 与桌面端 `localStorage['mediacrawler_accent']` 的值一致，
/// 颜色取桌面端浅色模式的品牌色（深色模式用更亮的变体）。
enum AccentColorChoice: String, CaseIterable, Identifiable, Codable {
    case azure
    case graphite
    case pine
    case teal
    case violet
    case rose
    case wine
    case ochre

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .azure: "湛蓝"
        case .graphite: "石墨"
        case .pine: "松绿"
        case .teal: "青碧"
        case .violet: "紫藤"
        case .rose: "玫瑰"
        case .wine: "酒红"
        case .ochre: "赭橙"
        }
    }

    /// 浅色模式下的品牌色（色块预览也用这个）。
    var light: Color {
        switch self {
        case .azure: Color(hex: 0x6573FF)
        case .graphite: Color(hex: 0x4B5563)
        case .pine: Color(hex: 0x3D8A6A)
        case .teal: Color(hex: 0x2A949A)
        case .violet: Color(hex: 0x7C6AC7)
        case .rose: Color(hex: 0xC75474)
        case .wine: Color(hex: 0x9B3C44)
        case .ochre: Color(hex: 0xC17429)
        }
    }

    /// 深色模式下的品牌色：更亮、饱和度略降，否则在深底上会「糊」。
    var dark: Color {
        switch self {
        case .azure: Color(hex: 0x98A2FF)
        case .graphite: Color(hex: 0xA7B0BD)
        case .pine: Color(hex: 0x7BC9A8)
        case .teal: Color(hex: 0x74CFD4)
        case .violet: Color(hex: 0xAEA0F0)
        case .rose: Color(hex: 0xEB93AC)
        case .wine: Color(hex: 0xD98E95)
        case .ochre: Color(hex: 0xE9A862)
        }
    }

    /// 品牌柔色底（胶囊、选中态背景）。
    var softLight: Color {
        light.opacity(0.12)
    }

    var softDark: Color {
        dark.opacity(0.20)
    }
}

/// 深浅模式。
enum ThemeMode: String, CaseIterable, Identifiable, Codable {
    case light
    case dark
    case system

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .light: "浅色"
        case .dark: "深色"
        case .system: "跟随系统"
        }
    }
}

/// 解析后的调色板。所有视图只通过 `@Environment(\.theme)` 取色，不写死颜色。
struct ThemePalette {
    let mode: ThemeMode
    let accent: AccentColorChoice
    let isDark: Bool

    // 背景层级：画布 → 一级卡片 → 二级卡片 → 输入/胶囊
    var background: Color { isDark ? Color(hex: 0x0F1418) : Color(hex: 0xF7FAFD) }
    var surface: Color { isDark ? Color(hex: 0x182026) : .white }
    var surfaceSecondary: Color { isDark ? Color(hex: 0x202B33) : Color(hex: 0xF1F6FA) }
    var surfaceElevated: Color { isDark ? Color(hex: 0x26333D) : .white }

    var textPrimary: Color { isDark ? Color(hex: 0xEEF3EF) : Color(hex: 0x172B3D) }
    var textSecondary: Color { isDark ? Color(hex: 0xA9B8C4) : Color(hex: 0x4A6072) }
    var textTertiary: Color { isDark ? Color(hex: 0x7C8E9B) : Color(hex: 0x7D8F9C) }

    var separator: Color { isDark ? Color(hex: 0x2B3944) : Color(hex: 0xDFE9F0) }
    var border: Color { isDark ? Color(hex: 0x33424E) : Color(hex: 0xD3E0E9) }

    var brand: Color { isDark ? accent.dark : accent.light }
    var brandSoft: Color { isDark ? accent.softDark : accent.softLight }
    var onBrand: Color { .white }

    var ok: Color { isDark ? Color(hex: 0x5CD6A0) : Color(hex: 0x1F8F62) }
    var warning: Color { isDark ? Color(hex: 0xF2B84B) : Color(hex: 0xC07A12) }
    var danger: Color { isDark ? Color(hex: 0xF27B7B) : Color(hex: 0xC23B3B) }

    /// 平台自身的品牌色（不随主题色变化 —— 与桌面端一致）。
    func platformColor(_ platform: Platform) -> Color {
        switch platform {
        case .xhs:
            Color(hex: 0xFF2442)
        case .douyin:
            isDark ? Color(hex: 0xE8EDF2) : Color(hex: 0x161823)
        case .bilibili:
            Color(hex: 0x00A1D6)
        case .zhihu:
            Color(hex: 0x0084FF)
        }
    }

    /// 平台柔色底。
    func platformSoft(_ platform: Platform) -> Color {
        platformColor(platform).opacity(isDark ? 0.22 : 0.10)
    }
}

private struct ThemePaletteKey: EnvironmentKey {
    static let defaultValue = ThemePalette(mode: .system, accent: .azure, isDark: false)
}

extension EnvironmentValues {
    var theme: ThemePalette {
        get { self[ThemePaletteKey.self] }
        set { self[ThemePaletteKey.self] = newValue }
    }
}

extension Color {
    init(hex: UInt32, alpha: Double = 1.0) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255.0,
            green: Double((hex >> 8) & 0xFF) / 255.0,
            blue: Double(hex & 0xFF) / 255.0,
            opacity: alpha
        )
    }
}

// MARK: - 间距 / 圆角 / 字号

enum Metrics {
    static let screenPadding: CGFloat = 16
    static let cardPadding: CGFloat = 14
    static let cardRadius: CGFloat = 16
    static let chipRadius: CGFloat = 999
    static let sectionSpacing: CGFloat = 20
    static let rowSpacing: CGFloat = 12
    /// 最小可点击高度（Apple HIG 44pt）。
    static let minTap: CGFloat = 44
}

enum Typography {
    static let pageTitle = Font.system(size: 26, weight: .bold, design: .rounded)
    static let sectionTitle = Font.system(size: 17, weight: .semibold)
    static let cardTitle = Font.system(size: 16, weight: .semibold)
    static let body = Font.system(size: 15)
    static let secondary = Font.system(size: 13)
    static let caption = Font.system(size: 12)
    static let micro = Font.system(size: 11, weight: .medium)
}

// MARK: - 常用组件

/// 卡片容器：统一圆角、背景与轻描边。
struct Card<Content: View>: View {
    @Environment(\.theme) private var theme
    let padding: CGFloat
    let content: Content

    init(padding: CGFloat = Metrics.cardPadding, @ViewBuilder content: () -> Content) {
        self.padding = padding
        self.content = content()
    }

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(theme.surface, in: RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous)
                    .strokeBorder(theme.separator.opacity(0.8), lineWidth: 0.5)
            )
    }
}

/// 胶囊按钮（筛选、平台勾选、排序）。
struct ChipButton: View {
    @Environment(\.theme) private var theme
    let title: String
    let isSelected: Bool
    var systemImage: String? = nil
    var tint: Color? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: 12, weight: .semibold))
                }
                Text(title)
                    .font(.system(size: 14, weight: isSelected ? .semibold : .regular))
                    .lineLimit(1)
            }
            .padding(.horizontal, 12)
            .frame(minHeight: 36)
            .foregroundStyle(isSelected ? (tint ?? theme.brand) : theme.textSecondary)
            .background(
                isSelected ? (tint ?? theme.brand).opacity(theme.isDark ? 0.22 : 0.10) : theme.surfaceSecondary,
                in: Capsule(style: .continuous)
            )
            .overlay(
                Capsule(style: .continuous)
                    .strokeBorder(isSelected ? (tint ?? theme.brand).opacity(0.55) : .clear, lineWidth: 1)
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .frame(minHeight: Metrics.minTap)
    }
}

/// 主按钮。
struct PrimaryButton: View {
    @Environment(\.theme) private var theme
    let title: String
    var systemImage: String? = nil
    var isEnabled: Bool = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: 14, weight: .semibold))
                }
                Text(title)
                    .font(.system(size: 16, weight: .semibold))
            }
            .frame(maxWidth: .infinity, minHeight: 48)
            .foregroundStyle(theme.onBrand)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(theme.brand.opacity(isEnabled ? 1 : 0.35))
            )
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
    }
}

/// 次级按钮（描边）。
struct SecondaryButton: View {
    @Environment(\.theme) private var theme
    let title: String
    var systemImage: String? = nil
    var tint: Color? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: 13, weight: .semibold))
                }
                Text(title)
                    .font(.system(size: 14, weight: .semibold))
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 40)
            .foregroundStyle(tint ?? theme.textPrimary)
            .background(theme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(theme.border, lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

/// 空状态。
struct EmptyStateView: View {
    @Environment(\.theme) private var theme
    let systemImage: String
    let title: String
    var message: String? = nil
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: systemImage)
                .font(.system(size: 40, weight: .light))
                .foregroundStyle(theme.textTertiary)
            Text(title)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(theme.textPrimary)
                .multilineTextAlignment(.center)
            if let message {
                Text(message)
                    .font(Typography.secondary)
                    .foregroundStyle(theme.textSecondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let actionTitle, let action {
                SecondaryButton(title: actionTitle, action: action)
                    .padding(.top, 4)
            }
        }
        .padding(32)
        .frame(maxWidth: .infinity)
    }
}

/// 分区标题。
struct SectionHeader: View {
    @Environment(\.theme) private var theme
    let title: String
    var subtitle: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(Typography.sectionTitle)
                .foregroundStyle(theme.textPrimary)
            if let subtitle {
                Text(subtitle)
                    .font(Typography.caption)
                    .foregroundStyle(theme.textTertiary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// 平台徽标（小圆点 + 名称）。
struct PlatformBadge: View {
    @Environment(\.theme) private var theme
    let platform: Platform
    var compact: Bool = false

    var body: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(theme.platformColor(platform))
                .frame(width: compact ? 6 : 8, height: compact ? 6 : 8)
            Text(platform.displayName)
                .font(.system(size: compact ? 11 : 12, weight: .medium))
                .foregroundStyle(theme.platformColor(platform))
                .lineLimit(1)
        }
    }
}

/// 平台图标样式（圆形底 + 字标）。不请求网络图标。
struct PlatformGlyph: View {
    @Environment(\.theme) private var theme
    let platform: Platform
    var size: CGFloat = 28

    var body: some View {
        ZStack {
            Circle()
                .fill(theme.platformSoft(platform))
            Text(Self.glyph(platform))
                .font(.system(size: size * 0.42, weight: .bold, design: .rounded))
                .foregroundStyle(theme.platformColor(platform))
        }
        .frame(width: size, height: size)
    }

    static func glyph(_ platform: Platform) -> String {
        switch platform {
        case .xhs: "红"
        case .douyin: "抖"
        case .bilibili: "B"
        case .zhihu: "知"
        }
    }
}

/// 加载指示器（带文案）。
struct LoadingRow: View {
    @Environment(\.theme) private var theme
    let text: String

    var body: some View {
        HStack(spacing: 10) {
            ProgressView()
                .tint(theme.brand)
            Text(text)
                .font(Typography.secondary)
                .foregroundStyle(theme.textSecondary)
        }
        .padding(.vertical, 8)
    }
}

/// 顶部提示条（错误 / 提醒）。
struct InlineNotice: View {
    @Environment(\.theme) private var theme
    let text: String
    var kind: Kind = .info
    var onDismiss: (() -> Void)? = nil

    enum Kind {
        case info, warning, error, success

        func color(_ theme: ThemePalette) -> Color {
            switch self {
            case .info: theme.brand
            case .warning: theme.warning
            case .error: theme.danger
            case .success: theme.ok
            }
        }

        func icon() -> String {
            switch self {
            case .info: "info.circle.fill"
            case .warning: "exclamationmark.triangle.fill"
            case .error: "xmark.octagon.fill"
            case .success: "checkmark.circle.fill"
            }
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: kind.icon())
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(kind.color(theme))
                .padding(.top, 1)
            Text(text)
                .font(Typography.secondary)
                .foregroundStyle(theme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let onDismiss {
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(theme.textTertiary)
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("关闭提示")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(kind.color(theme).opacity(theme.isDark ? 0.16 : 0.08),
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(kind.color(theme).opacity(0.35), lineWidth: 0.5)
        )
    }
}

/// 封面图：带占位与渐进加载。只接受已校验的 HTTPS URL。
struct RemoteCover: View {
    @Environment(\.theme) private var theme
    let url: URL?
    let platform: Platform
    var aspectRatio: CGFloat = 16.0 / 9.0
    var cornerRadius: CGFloat = 10

    var body: some View {
        ZStack {
            theme.surfaceSecondary
            if let url {
                AsyncImage(url: url, transaction: Transaction(animation: .easeIn(duration: 0.15))) { phase in
                    switch phase {
                    case .success(let image):
                        image.resizable().scaledToFill()
                    case .failure:
                        placeholder
                    case .empty:
                        placeholder
                    @unknown default:
                        placeholder
                    }
                }
            } else {
                placeholder
            }
        }
        .aspectRatio(aspectRatio, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }

    private var placeholder: some View {
        ZStack {
            LinearGradient(
                colors: [theme.platformSoft(platform), theme.surfaceSecondary],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            Text(PlatformGlyph.glyph(platform))
                .font(.system(size: 26, weight: .bold, design: .rounded))
                .foregroundStyle(theme.platformColor(platform).opacity(0.55))
        }
    }
}

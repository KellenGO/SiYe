// 四野 iOS —— 设置。
//
// 与桌面端「设置」对齐：外观（8 色 × 深浅）、搜索范围与数量、帮助与关于。
// 不在这里放账号（独立标签页）—— 账号是需要用户反复操作的高频入口。

import SwiftUI
import SiYeCore

struct SettingsPage: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var preferences: AppPreferences
    @Environment(\.theme) private var theme

    @State private var showOnboarding = false
    @State private var showAbout = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    header
                    appearanceSection
                    searchSection
                    readingSection
                    helpSection
                    aboutSection
                }
                .padding(.horizontal, Metrics.screenPadding)
                .padding(.bottom, 28)
            }
            .background(theme.background.ignoresSafeArea())
            .navigationBarHidden(true)
            .sheet(isPresented: $showOnboarding) {
                OnboardingView(onFinish: { _ in showOnboarding = false })
                    .environment(\.theme, theme)
            }
            .sheet(isPresented: $showAbout) {
                AboutSheet()
                    .environment(\.theme, theme)
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("设置")
                .font(Typography.pageTitle)
                .foregroundStyle(theme.textPrimary)
            Text("外观、搜索与阅读偏好")
                .font(.system(size: 12))
                .foregroundStyle(theme.textTertiary)
        }
        .padding(.top, 8)
    }

    // MARK: 外观

    private var appearanceSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "外观", subtitle: "主题色只管色相，深浅是独立开关")
            Card {
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("深浅模式")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(theme.textSecondary)
                        HStack(spacing: 8) {
                            ForEach(ThemeMode.allCases) { mode in
                                Button {
                                    preferences.themeMode = mode
                                } label: {
                                    HStack(spacing: 5) {
                                        Image(systemName: modeIcon(mode))
                                            .font(.system(size: 12))
                                        Text(mode.displayName)
                                            .font(.system(size: 13, weight: preferences.themeMode == mode ? .semibold : .regular))
                                    }
                                    .foregroundStyle(preferences.themeMode == mode ? theme.brand : theme.textSecondary)
                                    .frame(maxWidth: .infinity, minHeight: 38)
                                    .background(
                                        preferences.themeMode == mode ? theme.brandSoft : theme.surfaceSecondary,
                                        in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .strokeBorder(preferences.themeMode == mode ? theme.brand.opacity(0.5) : .clear, lineWidth: 1)
                                    )
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("themeMode\(mode.rawValue.capitalized)")
                            }
                        }
                    }

                    Divider().overlay(theme.separator)

                    VStack(alignment: .leading, spacing: 8) {
                        Text("主题色")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(theme.textSecondary)
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 10) {
                            ForEach(AccentColorChoice.allCases) { accent in
                                Button {
                                    preferences.accent = accent
                                } label: {
                                    VStack(spacing: 5) {
                                        ZStack {
                                            Circle()
                                                .fill(accent.light)
                                                .frame(width: 30, height: 30)
                                            if preferences.accent == accent {
                                                Image(systemName: "checkmark")
                                                    .font(.system(size: 12, weight: .heavy))
                                                    .foregroundStyle(.white)
                                            }
                                        }
                                        Text(accent.displayName)
                                            .font(.system(size: 11.5, weight: preferences.accent == accent ? .semibold : .regular))
                                            .foregroundStyle(preferences.accent == accent ? theme.textPrimary : theme.textTertiary)
                                    }
                                    .frame(maxWidth: .infinity, minHeight: 58)
                                    .background(
                                        preferences.accent == accent ? accent.softLight : .clear,
                                        in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    )
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("主题色 \(accent.displayName)")
                                .accessibilityAddTraits(preferences.accent == accent ? .isSelected : [])
                            }
                        }
                    }
                }
            }
        }
    }

    private func modeIcon(_ mode: ThemeMode) -> String {
        switch mode {
        case .light: "sun.max"
        case .dark: "moon"
        case .system: "circle.lefthalf.filled"
        }
    }

    // MARK: 搜索

    private var searchSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "搜索")
            Card {
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("每个平台取回数量")
                                .font(.system(size: 13.5))
                                .foregroundStyle(theme.textPrimary)
                            Spacer()
                            Text("\(preferences.limitPerPlatform) 条")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(theme.brand)
                                .monospacedDigit()
                        }
                        Slider(
                            value: Binding(
                                get: { Double(preferences.limitPerPlatform) },
                                set: { preferences.limitPerPlatform = Int($0) }
                            ),
                            in: Double(Platform.minLimitPerPlatform)...Double(Platform.maxLimitPerPlatform),
                            step: 5
                        )
                        .tint(theme.brand)
                        Text("数量越多，单轮耗时越长、越容易触发平台限制。默认 \(Platform.defaultLimitPerPlatform) 条比较稳。")
                            .font(.system(size: 11.5))
                            .foregroundStyle(theme.textTertiary)
                    }
                    Divider().overlay(theme.separator)
                    VStack(alignment: .leading, spacing: 8) {
                        Text("搜索范围")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(theme.textSecondary)
                        HStack(spacing: 8) {
                            ForEach(Platform.allCases) { platform in
                                ChipButton(
                                    title: platform.displayName,
                                    isSelected: preferences.selectedPlatforms.contains(platform),
                                    tint: theme.platformColor(platform)
                                ) {
                                    if preferences.selectedPlatforms.contains(platform) {
                                        preferences.selectedPlatforms.removeAll { $0 == platform }
                                    } else {
                                        preferences.selectedPlatforms.append(platform)
                                        preferences.selectedPlatforms.sort { lhs, rhs in
                                            (Platform.allCases.firstIndex(of: lhs) ?? 0) < (Platform.allCases.firstIndex(of: rhs) ?? 0)
                                        }
                                    }
                                }
                            }
                        }
                        Text("也可以随时在首页的「搜索范围」里改；这里只改默认值。")
                            .font(.system(size: 11.5))
                            .foregroundStyle(theme.textTertiary)
                    }
                }
            }
        }
    }

    // MARK: 阅读

    private var readingSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "阅读")
            Card {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("正文字号")
                            .font(.system(size: 13.5))
                            .foregroundStyle(theme.textPrimary)
                        Spacer()
                        Text("\(Int(preferences.readerFontSize)) pt")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(theme.brand)
                            .monospacedDigit()
                    }
                    Slider(value: Binding(get: { preferences.readerFontSize }, set: { preferences.readerFontSize = $0 }), in: 16...24, step: 1)
                        .tint(theme.brand)
                    Text("阅读页顶部的「AA」也能随时调；这个值会作为下次打开时的默认。")
                        .font(.system(size: 11.5))
                        .foregroundStyle(theme.textTertiary)
                }
            }
        }
    }

    // MARK: 帮助与关于

    private var helpSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "帮助")
            Card {
                VStack(spacing: 0) {
                    settingsRow(icon: "sparkles", title: "重新查看新手引导", subtitle: "再看一遍首页、搜索与收藏怎么用") {
                        showOnboarding = true
                    }
                    Divider().overlay(theme.separator)
                    settingsRow(icon: "text.book.closed", title: "功能与边界说明", subtitle: "哪些能站内读、哪些只能去原文") {
                        showAbout = true
                    }
                }
            }
        }
    }

    private var aboutSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "关于")
            Card {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 10) {
                        Image(systemName: "wave.3.right.circle.fill")
                            .font(.system(size: 30))
                            .foregroundStyle(theme.brand)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("四野 · iOS")
                                .font(.system(size: 16, weight: .bold))
                                .foregroundStyle(theme.textPrimary)
                            Text("版本 \(Bundle.main.appVersion)（\(Bundle.main.buildNumber)）")
                                .font(.system(size: 12))
                                .foregroundStyle(theme.textTertiary)
                        }
                        Spacer()
                    }
                    Text("四野是中文社交平台聚合搜索工具，目标平台为 B站、知乎、小红书、抖音。本仓库同时提供 Windows 桌面端与 iOS 客户端，二者共用同一套搜索、排序、阅读与收藏语义。")
                        .font(.system(size: 12.5))
                        .foregroundStyle(theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Divider().overlay(theme.separator)
                    Text("基于 MediaCrawler · 非商业学习许可 1.1")
                        .font(.system(size: 11.5))
                        .foregroundStyle(theme.textTertiary)
                }
            }
        }
    }

    private func settingsRow(icon: String, title: String, subtitle: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 14))
                    .foregroundStyle(theme.brand)
                    .frame(width: 26)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 14.5, weight: .medium))
                        .foregroundStyle(theme.textPrimary)
                    Text(subtitle)
                        .font(.system(size: 11.5))
                        .foregroundStyle(theme.textTertiary)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(theme.textTertiary)
            }
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// 功能与边界说明。
struct AboutSheet: View {
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(Self.sections, id: \.title) { section in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(section.title)
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(theme.textPrimary)
                            Text(section.body)
                                .font(.system(size: 13))
                                .foregroundStyle(theme.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                                .lineSpacing(3)
                        }
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(theme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .strokeBorder(theme.separator.opacity(0.7), lineWidth: 0.5)
                        )
                    }
                }
                .padding(16)
            }
            .background(theme.background.ignoresSafeArea())
            .navigationTitle("功能与边界")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") { dismiss() }
                        .foregroundStyle(theme.brand)
                }
            }
        }
    }

    static let sections: [(title: String, body: String)] = [
        ("搜索",
         "B站与知乎走原生请求（B站签名使用公开的 WBI 协议；知乎需要登录态）。小红书与抖音通过内置的官方网页读取页面已经渲染出的结果，不重算它们随时会变的签名，也不绕过验证码。某个平台失败时只影响它自己，可单独重试。"),
        ("阅读",
         "知乎回答与文章可在站内阅读正文；如果搜索响应本身已带正文，打开时不会再请求平台。小红书图文笔记、抖音视频的文字与封面也可在站内查看。B站视频与抖音视频的播放请前往官方页面。"),
        ("收藏与历史",
         "收藏、稍后再看、自建收藏夹、备注、观看历史与搜索历史都只保存在这台设备。一条内容可以属于多个收藏夹，但底层只存一份。取消收藏会连备注与归属一起从本机移除。"),
        ("不做什么",
         "不代过验证码、不保存账号密码、不做云端采集、不做批量或高频抓取、不自动点赞或评论。平台内容与商标归各平台所有，请遵守其条款与适用法律。"),
        ("已知限制",
         "平台页面与接口随时可能改版，改版后对应平台可能暂时读不到结果或正文；这时会给出失败原因，你可以前往官方页面查看。热词来自公开榜单，小红书没有全站热榜，因此不参与。"),
    ]
}

extension Bundle {
    var appVersion: String {
        (infoDictionary?["CFBundleShortVersionString"] as? String) ?? "1.0.0"
    }

    var buildNumber: String {
        (infoDictionary?["CFBundleVersion"] as? String) ?? "1"
    }
}

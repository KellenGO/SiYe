// 四野 iOS —— 账号与登录。
//
// 每个平台一张卡片：状态 + 「打开官方页面登录」+「确认登录状态」+「清除该平台」。
// 登录必须发生在**官方页面**里（四野不代填账号密码、不代过验证码）。
// 登录完成后回到 App，点「刷新状态」确认；确认已登录的平台才能在搜索里可用。

import SwiftUI
import SiYeCore
import WebKit

struct AccountsPage: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var preferences: AppPreferences
    @Environment(\.theme) private var theme
    @Binding var focusPlatform: Platform?

    @State private var browserPlatform: Platform?
    @State private var refreshing: Platform?
    @State private var confirmSignOut = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    header
                    intro
                    ForEach(Platform.allCases) { platform in
                        platformCard(platform)
                    }
                    sessionTools
                }
                .padding(.horizontal, Layout.screenPadding)
                .padding(.bottom, 28)
            }
            .background(theme.background.ignoresSafeArea())
            .navigationBarHidden(true)
            .sheet(item: $browserPlatform) { platform in
                OfficialLoginSheet(platform: platform) {
                    Task { await model.refreshSessionStatus(for: platform) }
                }
                .environmentObject(model)
                .environment(\.theme, theme)
            }
            .confirmationDialog("清除本机全部网页登录数据？", isPresented: $confirmSignOut, titleVisibility: .visible) {
                Button("清除登录数据", role: .destructive) {
                    Task { await model.signOutAll() }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("会清除四个平台在本机的网页登录状态；收藏、历史与设置不受影响。清除后需要重新登录。")
            }
            .task {
                await model.refreshAllSessions()
                if let focusPlatform {
                    browserPlatform = focusPlatform
                    self.focusPlatform = nil
                }
            }
            .onChange(of: focusPlatform) { _, newValue in
                if let newValue {
                    browserPlatform = newValue
                    focusPlatform = nil
                }
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("账号")
                .font(Typography.pageTitle)
                .foregroundStyle(theme.textPrimary)
            Text("登录在平台官方页面完成，四野不保存账号密码")
                .font(.system(size: 12))
                .foregroundStyle(theme.textTertiary)
        }
        .padding(.top, 8)
    }

    private var intro: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "lock.shield")
                .font(.system(size: 14))
                .foregroundStyle(theme.brand)
            Text("先登录常用的 1–2 个平台就够。登录状态只保存在本机；某个平台提示「需要登录」时回来这里重新登录即可，不影响其它平台。")
                .font(.system(size: 12.5))
                .foregroundStyle(theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .background(theme.brandSoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func platformCard(_ platform: Platform) -> some View {
        let status = model.sessionStatuses[platform] ?? .unknown
        let isSelected = preferences.selectedPlatforms.contains(platform)
        return Card {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    PlatformGlyph(platform: platform, size: 36)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(platform.displayName)
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(theme.textPrimary)
                            statusBadge(status)
                        }
                        Text(capabilityNote(platform))
                            .font(.system(size: 11.5))
                            .foregroundStyle(theme.textTertiary)
                            .lineLimit(2)
                    }
                    Spacer()
                    if refreshing == platform {
                        ProgressView().scaleEffect(0.7)
                    }
                }

                HStack(spacing: 8) {
                    SecondaryButton(title: "打开官方页面", systemImage: "safari") {
                        browserPlatform = platform
                    }
                    SecondaryButton(title: "刷新状态", systemImage: "arrow.clockwise") {
                        Task {
                            refreshing = platform
                            await model.refreshSessionStatus(for: platform)
                            refreshing = nil
                        }
                    }
                }

                HStack(spacing: 8) {
                    Toggle(isOn: Binding(
                        get: { isSelected },
                        set: { newValue in
                            if newValue {
                                if !preferences.selectedPlatforms.contains(platform) {
                                    preferences.selectedPlatforms.append(platform)
                                }
                            } else {
                                preferences.selectedPlatforms.removeAll { $0 == platform }
                            }
                        }
                    )) {
                        Text("用于搜索")
                            .font(.system(size: 13))
                            .foregroundStyle(theme.textSecondary)
                    }
                    .tint(theme.platformColor(platform))
                    .labelsHidden()
                    Text("用于搜索")
                        .font(.system(size: 13))
                        .foregroundStyle(theme.textSecondary)
                    Spacer()
                }
            }
        }
    }

    private func statusBadge(_ status: SessionStore.SessionStatus) -> some View {
        let color: Color
        switch status {
        case .signedIn: color = theme.ok
        case .signedOut: color = theme.textTertiary
        case .unknown: color = theme.warning
        }
        return Text(status.displayName)
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(color.opacity(0.13), in: Capsule(style: .continuous))
    }

    private func capabilityNote(_ platform: Platform) -> String {
        switch platform {
        case .bilibili:
            return "搜索与视频信息走原生请求；视频播放需在官方页面"
        case .zhihu:
            return "搜索与回答正文需要登录；未登录时搜索会提示登录"
        case .xhs:
            return "搜索与笔记正文通过官方网页读取，需要登录"
        case .douyin:
            return "搜索与视频文字通过官方网页读取，需要登录"
        }
    }

    private var sessionTools: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "会话", subtitle: "所有登录数据只保存在本机，卸载 App 即清除")
            Card {
                VStack(spacing: 10) {
                    HStack {
                        Text("清除全部网页登录数据")
                            .font(.system(size: 14))
                            .foregroundStyle(theme.textPrimary)
                        Spacer()
                        Button("清除") {
                            confirmSignOut = true
                        }
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(theme.danger)
                        .buttonStyle(.plain)
                    }
                    Divider().overlay(theme.separator)
                    Text("四野没有云端服务，所有请求都从这台设备直接发往各平台。")
                        .font(.system(size: 12))
                        .foregroundStyle(theme.textTertiary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }
}

/// 官方登录页（可见 WebView）。用户在里面扫码/输密码；四野不读取表单内容。
struct OfficialLoginSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss
    let platform: Platform
    let onFinish: () -> Void

    @State private var isLoading = true
    @State private var hasNavigated = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if isLoading {
                    ProgressView(value: 0.5)
                        .progressViewStyle(.linear)
                        .tint(theme.brand)
                }
                OfficialWebView(
                    url: platform.loginURL ?? platform.homeURL ?? URL(string: "https://www.bilibili.com")!,
                    isLoading: $isLoading,
                    onFinish: { hasNavigated = true }
                )
            }
            .background(theme.background)
            .navigationTitle("\(platform.displayName) · 官方页面")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("关闭") { dismiss() }
                        .foregroundStyle(theme.textSecondary)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("我已完成登录") {
                        onFinish()
                        dismiss()
                    }
                    .fontWeight(.semibold)
                    .foregroundStyle(theme.brand)
                }
            }
            .safeAreaInset(edge: .bottom) {
                HStack(spacing: 8) {
                    Image(systemName: "info.circle")
                        .font(.system(size: 12))
                        .foregroundStyle(theme.textTertiary)
                    Text("在这里完成登录或验证后，点右上角「我已完成登录」，再回账号页刷新状态。")
                        .font(.system(size: 11.5))
                        .foregroundStyle(theme.textTertiary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.ultraThinMaterial)
            }
        }
        .presentationDetents([.large])
    }
}

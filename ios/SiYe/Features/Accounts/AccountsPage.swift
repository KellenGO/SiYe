// 登录、验证和状态检查都由用户主动发起。
import SwiftUI
import SiYeCore

struct AccountsPage: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var preferences: AppPreferences
    @Environment(\.theme) private var theme
    @Binding var focusPlatform: Platform?
    @State private var browserPlatform: Platform?
    @State private var confirmSignOut = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(Platform.allCases) { platform in
                        accountRow(platform)
                    }
                } header: {
                    Text("平台登录")
                } footer: {
                    Text("默认以手机版官方网页登录，必要时可在右上角切换桌面版。登录成功后会自动识别并保存本机状态。")
                }

                Section("用于搜索") {
                    ForEach(Platform.allCases) { platform in
                        Toggle(platform.displayName, isOn: enabled(platform))
                    }
                }

                Section {
                    Button(role: .destructive) {
                        confirmSignOut = true
                    } label: {
                        HStack {
                            Label("清除网页登录数据", systemImage: "trash")
                            Spacer()
                            if model.isClearingSessions { ProgressView() }
                        }
                    }
                    .accessibilityIdentifier("clearWebData")
                } footer: {
                    Text("登录数据只保存在这台设备上。清除后需要重新登录，收藏和历史会保留。")
                }
            }
            .scrollContentBackground(.hidden)
            .background(theme.background)
            .navigationTitle("账号")
            .task { await model.syncStoredSessions() }
            .sheet(item: $browserPlatform) { platform in
                OfficialPageSheet(
                    platform: platform,
                    url: platform.loginURL,
                    forLogin: true,
                    onVerifyNative: { await model.verifyNativeSession(for: $0) },
                    onLoginVerified: { model.completeInSheetLogin(for: platform) }
                )
                .onDisappear {
                    if model.sessionStatuses[platform] != .signedIn {
                        Task { await model.refreshSessionStatus(for: platform, afterLogin: true) }
                    }
                }
            }
            .confirmationDialog("清除所有平台在本机的网页登录数据？", isPresented: $confirmSignOut, titleVisibility: .visible) {
                Button("清除登录数据", role: .destructive) {
                    Task { await model.signOutAll() }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("收藏、备注和浏览记录会保留。链接的临时访问参数会一并清除，部分内容可能需要重新搜索。")
            }
            .onChange(of: focusPlatform, initial: true) { _, platform in
                if let platform {
                    browserPlatform = platform
                    focusPlatform = nil
                }
            }
        }
    }

    private func accountRow(_ platform: Platform) -> some View {
        let status = model.sessionStatuses[platform] ?? .unknown
        let checking = model.sessionChecks[platform] != nil
        return HStack(spacing: 10) {
            Button {
                browserPlatform = platform
            } label: {
                HStack(spacing: 12) {
                    PlatformGlyph(platform: platform, size: 38).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(platform.displayName).font(.headline).foregroundStyle(theme.textPrimary)
                        Text(checking ? "正在检查…" : status.displayName)
                            .font(.subheadline)
                            .foregroundStyle(statusColor(status))
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("打开官方页面登录或验证")
            .accessibilityIdentifier("account.\(platform.id)")
            Divider().frame(height: 24)
            Button {
                Task { await model.refreshSessionStatus(for: platform) }
            } label: {
                Group {
                    if checking { ProgressView() }
                    else { Image(systemName: "arrow.clockwise") }
                }
                .frame(width: Metrics.minTap, height: Metrics.minTap)
                .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("刷新\(platform.displayName)登录状态")
            .disabled(checking)
        }
        .padding(.vertical, 4)
    }

    private func statusColor(_ status: SessionStore.SessionStatus) -> Color {
        switch status {
        case .signedIn: theme.ok
        case .captured: theme.brand
        case .unknown, .signedOut: theme.textSecondary
        }
    }

    private func enabled(_ platform: Platform) -> Binding<Bool> {
        Binding(
            get: { preferences.selectedPlatforms.contains(platform) },
            set: { selected in
                preferences.selectedPlatforms = Platform.allCases.filter {
                    $0 == platform ? selected : preferences.selectedPlatforms.contains($0)
                }
            }
        )
    }
}

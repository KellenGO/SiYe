// 四野 iOS —— 应用入口。
//
// 启动顺序（与桌面端一致）：
// 1. 首次运行先走「使用须知」接受门；
// 2. 接受后进入首页，并在后台取一次热搜；
// 3. 引导（可跳过）以覆盖层形式出现，不阻断使用。

import SwiftUI
import UIKit
import SiYeCore

@main
struct SiYeApp: App {
    @StateObject private var model = makeLaunchModel()

    private static func makeLaunchModel() -> AppModel {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-siye.uiTestReset") {
            return UITestFixtures.makeModel()
        }
        #endif
        return AppModel()
    }

    init() {
        // 未选中的标签图标默认是纯黑（很重），改成系统次要文字色；选中色由
        // `.tint(theme.brand)` 控制。只改这一个属性，不覆盖 TabBar 的外观，
        // 这样 iOS 26/27 的悬浮玻璃标签栏样式不会被破坏。
        UITabBar.appearance().unselectedItemTintColor = UIColor.secondaryLabel
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
                .environmentObject(model.preferences)
        }
    }
}

struct RootView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var preferences: AppPreferences
    @Environment(\.colorScheme) private var systemScheme

    private var palette: ThemePalette {
        preferences.palette(systemIsDark: systemScheme == .dark)
    }

    var body: some View {
        ZStack {
            palette.background.ignoresSafeArea()
            if preferences.licenseAccepted {
                MainTabs()
                    .disabled(model.isClearingSessions)
                    .task { await model.syncStoredSessions() }
                    .task { await model.loadTrendingIfNeeded() }
                    .transition(.opacity)
            } else {
                LicenseGateView { accepted in
                    withAnimation(.easeInOut(duration: 0.25)) {
                        preferences.licenseAccepted = accepted
                    }
                }
                .transition(.opacity)
            }
        }
        #if DEBUG || SIYE_FEEDBACK
        .background {
            #if DEBUG
            if !ProcessInfo.processInfo.arguments.contains("-siye.uiTestReset") {
                FeedbackAnchor(model: model).frame(width: 0, height: 0)
            }
            #else
            FeedbackAnchor(model: model).frame(width: 0, height: 0)
            #endif
        }
        .onChange(of: model.searchSnapshot) { old, new in
            for platform in new.platforms {
                guard let state = new.states[platform], old.states[platform] != state else { continue }
                FeedbackLog.record("search " + FeedbackLog.summary(state))
            }
        }
        .onChange(of: model.sessionStatuses) { old, new in
            for platform in Platform.allCases where old[platform] != new[platform] {
                FeedbackLog.record("session \(platform.rawValue) \((new[platform] ?? .unknown).rawValue)")
            }
        }
        #endif
        .tint(palette.brand)
        .preferredColorScheme(preferredScheme)
        .animation(.easeInOut(duration: 0.2), value: preferences.licenseAccepted)
        .overlay(alignment: .bottom) {
            if let toast = model.toast {
                ToastView(toast: toast)
                    .allowsHitTesting(false)
                    .padding(.bottom, 76)
                    .onAppear {
                        UIAccessibility.post(notification: .announcement, argument: toast.text)
                    }
                    .transition(.opacity)
                    .task(id: toast.id) {
                        // 4 秒后自动消失；每条 toast 独立计时。
                        try? await Task.sleep(nanoseconds: 4_000_000_000)
                        if !Task.isCancelled, model.toast?.id == toast.id {
                            withAnimation(.easeOut(duration: 0.2)) {
                                model.toast = nil
                            }
                        }
                    }
            }
        }
        .animation(.easeInOut(duration: 0.2), value: model.toast?.id)
        .environment(\.theme, palette)
    }

    private var preferredScheme: ColorScheme? {
        switch preferences.themeMode {
        case .light: .light
        case .dark: .dark
        case .system: nil
        }
    }
}

/// 底部浮层提示。
struct ToastView: View {
    @Environment(\.theme) private var theme
    let toast: ToastMessage

    private var color: Color {
        switch toast.kind {
        case .info: theme.brand
        case .success: theme.ok
        case .warning: theme.warning
        case .error: theme.danger
        }
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(color)
            Text(toast.text)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(theme.textPrimary)
                .lineLimit(3)
                .multilineTextAlignment(.leading)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial, in: Capsule(style: .continuous))
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(color.opacity(0.35), lineWidth: 0.5)
        )
        .shadow(color: .black.opacity(theme.isDark ? 0.35 : 0.10), radius: 12, y: 4)
        .padding(.horizontal, 24)
    }

    private var icon: String {
        switch toast.kind {
        case .info: "info.circle.fill"
        case .success: "checkmark.circle.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .error: "xmark.octagon.fill"
        }
    }
}

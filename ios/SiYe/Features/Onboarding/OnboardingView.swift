// 四野 iOS —— 新手引导。
//
// 与桌面端七步教程对应，但在手机上改成「一页一个概念」的卡片式引导：
// 手机屏幕放不下「跟着目标走的高亮框选」，强行做会遮住要讲的东西。
// 引导可随时跳过，跳过后可在设置里重开；不再自动弹出的选择也会被记住。

import SwiftUI
import SiYeCore

struct OnboardingView: View {
    @Environment(\.theme) private var theme
    /// 参数为 true 表示用户勾选了「以后不再自动提示」。
    let onFinish: (Bool) -> Void

    @State private var step = 0
    @State private var neverShowAgain = false

    private var steps: [OnboardingStep] { OnboardingStep.all }

    var body: some View {
        VStack(spacing: 0) {
            // 顶部：进度 + 跳过
            HStack {
                Text("第 \(step + 1) / \(steps.count) 步")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(theme.textTertiary)
                Spacer()
                Button("跳过引导") {
                    onFinish(neverShowAgain)
                }
                .accessibilityIdentifier("skipOnboardingButton")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(theme.textSecondary)
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)

            // 进度条
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(theme.surfaceSecondary)
                    Capsule()
                        .fill(theme.brand)
                        .frame(width: proxy.size.width * CGFloat(step + 1) / CGFloat(steps.count))
                }
            }
            .frame(height: 4)
            .padding(.horizontal, 20)
            .padding(.top, 10)

            TabView(selection: $step) {
                ForEach(Array(steps.enumerated()), id: \.offset) { index, item in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 20, style: .continuous)
                                    .fill(theme.brandSoft)
                                    .frame(width: 76, height: 76)
                                Image(systemName: item.icon)
                                    .font(.system(size: 32, weight: .semibold))
                                    .foregroundStyle(theme.brand)
                            }
                            Text(item.title)
                                .font(.system(size: 24, weight: .bold, design: .rounded))
                                .foregroundStyle(theme.textPrimary)
                                .fixedSize(horizontal: false, vertical: true)
                            Text(item.body)
                                .font(.system(size: 15))
                                .foregroundStyle(theme.textSecondary)
                                .lineSpacing(4)
                                .fixedSize(horizontal: false, vertical: true)
                            if let hint = item.hint {
                                HStack(alignment: .top, spacing: 8) {
                                    Image(systemName: "lightbulb.fill")
                                        .font(.system(size: 12))
                                        .foregroundStyle(theme.warning)
                                    Text(hint)
                                        .font(.system(size: 13))
                                        .foregroundStyle(theme.textSecondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                .padding(12)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(theme.warning.opacity(theme.isDark ? 0.14 : 0.08),
                                            in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 20)
                        .padding(.top, 24)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .tag(index)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))

            // 底部操作
            VStack(spacing: 10) {
                if step == steps.count - 1 {
                    Toggle(isOn: $neverShowAgain) {
                        Text("以后不再自动提示")
                            .font(.system(size: 13))
                            .foregroundStyle(theme.textSecondary)
                    }
                    .tint(theme.brand)
                }
                HStack(spacing: 10) {
                    if step > 0 {
                        SecondaryButton(title: "上一步", systemImage: "chevron.left") {
                            withAnimation(.easeInOut(duration: 0.2)) { step -= 1 }
                        }
                    }
                    PrimaryButton(title: step == steps.count - 1 ? "开始使用四野" : "下一步",
                                  systemImage: step == steps.count - 1 ? "checkmark" : "chevron.right") {
                        if step == steps.count - 1 {
                            onFinish(neverShowAgain)
                        } else {
                            withAnimation(.easeInOut(duration: 0.2)) { step += 1 }
                        }
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .padding(.bottom, 12)
            .background(.ultraThinMaterial)
        }
        .background(theme.background.ignoresSafeArea())
        .interactiveDismissDisabled(false)
    }
}

struct OnboardingStep {
    let icon: String
    let title: String
    let body: String
    var hint: String? = nil

    static let all: [OnboardingStep] = [
        OnboardingStep(
            icon: "person.crop.circle.badge.checkmark",
            title: "先连接平台",
            body: "四野借用你在各平台官方页面登录后的会话去搜索。打开「账号」，选一个常用平台点「打开官方页面」，在里面扫码或登录，完成后回来点「刷新状态」。",
            hint: "先连 1–2 个就够。B站与知乎不登录也能用 B站；知乎必须登录才能搜索。"
        ),
        OnboardingStep(
            icon: "magnifyingglass",
            title: "一次搜四个平台",
            body: "在首页输入关键词，勾上要搜的平台，点「开始搜索」。四个平台会同时开始，谁先回来谁先显示；某一个失败不影响其它平台。",
            hint: "小红书与抖音的首轮搜索需要内置官方网页加载，通常比 B站/知乎慢几秒。"
        ),
        OnboardingStep(
            icon: "arrow.up.arrow.down",
            title: "换排序与筛选",
            body: "结果页顶部的「综合 / 最新 / 互动」只重排已经搜到的内容，不会重新请求平台。点右上角的筛选按钮可以在结果内查找关键词、只看视频或图文。",
            hint: "「换一批」会往后叠加新内容，「刷新结果」是整组重搜，两者不一样。"
        ),
        OnboardingStep(
            icon: "star",
            title: "收藏与稍后再看",
            body: "结果卡片上的「收藏」和「稍后看」是两条独立的线。收藏的内容会保存在这台设备上，可放进自建收藏夹并写备注（最多 1000 字）。",
            hint: "收藏页可导出 JSON 备份；换机或重装前建议导出一份。"
        ),
        OnboardingStep(
            icon: "book",
            title: "站内阅读",
            body: "知乎回答与文章、小红书图文笔记可以在 App 内直接读正文。阅读页右上角的「AA」调字号，「safari」按钮随时可以去官方页面看。",
            hint: "视频播放会跳到官方 App 或网页——我们不代理视频流。"
        ),
        OnboardingStep(
            icon: "clock.arrow.circlepath",
            title: "历史都在这台设备",
            body: "打开过的内容会自动记录在「历史」，只在本地保存。收藏、历史、设置都写在这台设备上，四野没有任何云端服务。",
            hint: "卸载 App 会一并清除这些数据。"
        ),
        OnboardingStep(
            icon: "gearshape",
            title: "调成你喜欢的样子",
            body: "「设置」里可以换 8 种主题色、切换深色模式、调每平台取回数量和正文字号。偏好会记住，下次打开还是这样。",
            hint: "深色模式选「跟随系统」就会跟着手机的深浅色走。"
        ),
    ]
}

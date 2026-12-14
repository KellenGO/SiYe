// 四野 iOS —— 使用须知（首次启动接受门）。
//
// 与桌面端 `LicenseDisclaimer.tsx` 同义：四野只做聚合搜索与站内阅读，
// 不绕过登录、不做批量抓取；首次使用必须明确知情。拒绝则停在此页，
// 不显示任何搜索功能。

import SwiftUI

struct LicenseGateView: View {
    @Environment(\.theme) private var theme
    let onDecision: (Bool) -> Void

    @State private var declined = false

    var body: some View {
        if declined {
            declinedView
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    header
                    warningCard
                    pointsCard
                    footer
                }
                .padding(20)
                .padding(.top, 24)
            }
            .safeAreaInset(edge: .bottom) {
                actionBar
            }
            .background(theme.background.ignoresSafeArea())
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(theme.brandSoft)
                    .frame(width: 52, height: 52)
                Image(systemName: "shield.lefthalf.filled")
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(theme.brand)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text("欢迎使用四野")
                    .font(.system(size: 24, weight: .bold, design: .rounded))
                    .foregroundStyle(theme.textPrimary)
                Text("中文社交平台聚合搜索 · iOS 版")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(theme.textSecondary)
            }
        }
        .padding(.top, 8)
    }

    private var warningCard: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(theme.warning)
                .font(.system(size: 15))
            Text("使用前请确认你已了解：四野只做有限、克制的个人使用，不提供任何绕过平台限制或批量采集的能力。")
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(theme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .background(theme.warning.opacity(theme.isDark ? 0.16 : 0.10),
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var pointsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            point(
                number: 1,
                title: "仅用于个人学习与研究",
                body: "本项目基于 MediaCrawler，保留非商业学习许可（NON-COMMERCIAL LEARNING LICENSE 1.1）。不得用于商业用途，不得大规模抓取或干扰平台正常运营。"
            )
            Divider().overlay(theme.separator)
            point(
                number: 2,
                title: "登录在你的账号页完成",
                body: "四野借用你本人在官方页面登录后的会话去搜索与阅读。登录、验证码与平台侧的任何操作都在官方页面里由你本人完成，四野不代过验证、不保存账号密码。"
            )
            Divider().overlay(theme.separator)
            point(
                number: 3,
                title: "数据只保存在这台设备",
                body: "收藏、稍后看、历史与设置只写入本机；没有任何云端采集或上传服务。清除 App 数据或卸载会同时清除这些内容，重要收藏建议在收藏页导出备份。"
            )
            Divider().overlay(theme.separator)
            point(
                number: 4,
                title: "平台内容与商标归各平台所有",
                body: "搜索结果、正文与图片来自 B站、知乎、小红书、抖音。请在遵守各平台条款与适用法律的前提下使用，不要将内容用于侵权或骚扰。"
            )
        }
        .padding(16)
        .background(theme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(theme.separator.opacity(0.7), lineWidth: 0.5)
        )
    }

    private func point(number: Int, title: String, body: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text("\(number)")
                .font(.system(size: 13, weight: .heavy, design: .rounded))
                .foregroundStyle(theme.brand)
                .frame(width: 22, height: 22)
                .background(theme.brandSoft, in: Circle())
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundStyle(theme.textPrimary)
                Text(body)
                    .font(.system(size: 13))
                    .foregroundStyle(theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .lineSpacing(2)
            }
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("继续即表示你已阅读并同意以上说明与项目许可证。")
                .font(.system(size: 12.5))
                .foregroundStyle(theme.textSecondary)
            Text("四野不提供任何平台账号、代理或代登录服务。")
                .font(.system(size: 12.5))
                .foregroundStyle(theme.textTertiary)
        }
        .padding(.bottom, 8)
    }

    private var actionBar: some View {
        VStack(spacing: 10) {
            PrimaryButton(title: "我已了解，开始使用", systemImage: "checkmark") {
                onDecision(true)
            }
            .accessibilityIdentifier("acceptLicenseButton")
            Button {
                declined = true
            } label: {
                Text("不接受")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(theme.textTertiary)
                    .frame(maxWidth: .infinity, minHeight: 40)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 20)
        .padding(.top, 10)
        .padding(.bottom, 8)
        .background(.ultraThinMaterial)
    }

    private var declinedView: some View {
        VStack(spacing: 14) {
            Image(systemName: "hand.raised.fill")
                .font(.system(size: 44))
                .foregroundStyle(theme.danger)
            Text("未接受使用须知")
                .font(.system(size: 20, weight: .bold))
                .foregroundStyle(theme.textPrimary)
            Text("四野无法在未接受说明的情况下使用。\n如果你改变主意，可以重新打开 App。")
                .font(.system(size: 14))
                .foregroundStyle(theme.textSecondary)
                .multilineTextAlignment(.center)
                .lineSpacing(3)
            SecondaryButton(title: "返回查看说明") {
                declined = false
            }
            .padding(.top, 6)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.background.ignoresSafeArea())
    }
}

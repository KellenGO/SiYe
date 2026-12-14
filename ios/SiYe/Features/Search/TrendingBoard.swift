// 四野 iOS —— 首页热搜卡片。
//
// 只展示抖音 / B站 / 知乎（小红书没有全站热榜，桌面端已决定不接入）。
// 一次只显示一个平台的词，标签切换；点一条直接搜它。

import SwiftUI
import SiYeCore

struct TrendingBoard: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var preferences: AppPreferences
    @Environment(\.theme) private var theme
    let onPick: (String) -> Void

    @State private var selected: Platform = .douyin
    /// 从平台热词点进来的词：如果当前勾选平台为空，则提示先勾选（与桌面端一致）。
    private var platforms: [Platform] { TrendingEndpoints.platforms }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                ForEach(platforms) { platform in
                    Button {
                        selected = platform
                    } label: {
                        HStack(spacing: 5) {
                            PlatformGlyph(platform: platform, size: 18)
                            Text(platform.displayName)
                                .font(.system(size: 13, weight: selected == platform ? .semibold : .regular))
                                .foregroundStyle(selected == platform ? theme.platformColor(platform) : theme.textSecondary)
                        }
                        .padding(.horizontal, 10)
                        .frame(minHeight: 34)
                        .background(
                            selected == platform ? theme.platformSoft(platform) : theme.surfaceSecondary,
                            in: Capsule(style: .continuous)
                        )
                        .overlay(
                            Capsule(style: .continuous)
                                .strokeBorder(selected == platform ? theme.platformColor(platform).opacity(0.5) : .clear, lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected == platform ? .isSelected : [])
                }
                Spacer()
            }

            let result = model.trendingResults[selected]
            if let result, result.failed {
                Card {
                    HStack(spacing: 8) {
                        Image(systemName: "wifi.exclamationmark")
                            .foregroundStyle(theme.textTertiary)
                        Text("暂时没取到 \(selected.displayName) 的热词，点右上角刷新再试。")
                            .font(.system(size: 13))
                            .foregroundStyle(theme.textSecondary)
                    }
                }
            } else if let result, !result.words.isEmpty {
                VStack(spacing: 0) {
                    ForEach(Array(result.words.enumerated()), id: \.element.id) { index, entry in
                        Button {
                            pick(entry.word)
                        } label: {
                            HStack(spacing: 10) {
                                Text("\(index + 1)")
                                    .font(.system(size: 13, weight: index < 3 ? .heavy : .medium, design: .rounded))
                                    .foregroundStyle(index < 3 ? theme.platformColor(selected) : theme.textTertiary)
                                    .frame(width: 22, alignment: .leading)
                                Text(entry.word)
                                    .font(.system(size: 14.5))
                                    .foregroundStyle(theme.textPrimary)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)
                                Spacer(minLength: 6)
                                if let heat = entry.heat, heat > 0 {
                                    Text(MetricFormatter.compact(heat))
                                        .font(.system(size: 11.5, weight: .medium))
                                        .foregroundStyle(theme.textTertiary)
                                        .monospacedDigit()
                                }
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        if index < result.words.count - 1 {
                            Divider().overlay(theme.separator).padding(.leading, 46)
                        }
                    }
                }
                .background(theme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(theme.separator.opacity(0.7), lineWidth: 0.5)
                )
                Text("热词来自公开榜单，点一条会用当前勾选的平台直接搜索。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(theme.textTertiary)
            } else {
                Card {
                    LoadingRow(text: "正在取回热词…")
                }
            }
        }
    }

    private func pick(_ word: String) {
        if preferences.selectedPlatforms.isEmpty {
            model.toast = ToastMessage(text: "先在上方勾选至少一个平台，再点热词", kind: .warning)
            return
        }
        onPick(word)
    }
}

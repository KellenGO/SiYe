import SwiftUI
import SiYeCore

struct TrendingBoard: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.theme) private var theme
    @Environment(\.dynamicTypeSize) private var typeSize
    let onPick: (String) -> Void
    @State private var selected: Platform?
    @State private var expanded = false

    private var current: Platform {
        if let selected { return selected }
        let priority: [Platform] = [.bilibili, .douyin, .zhihu]
        return priority.first { model.trendingResults[$0]?.words.isEmpty == false } ?? .bilibili
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text("热搜榜")
                    .font(Typography.sectionTitle)
                    .foregroundStyle(theme.textPrimary)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button {
                    Task { await model.refreshTrending() }
                } label: {
                    Group {
                        if model.trendingLoading { ProgressView().controlSize(.small) }
                        else { Image(systemName: "arrow.clockwise").font(.body.weight(.medium)) }
                    }
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(theme.textSecondary)
                .disabled(model.trendingLoading)
                .accessibilityLabel("刷新热搜")
            }

            Picker("热搜平台", selection: Binding(
                get: { current },
                set: { selected = $0; expanded = false }
            )) {
                ForEach(TrendingEndpoints.platforms) { platform in
                    Text(platform.displayName).tag(platform)
                }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("trendingPicker")
            .onChange(of: model.trendingResults, initial: true) { _, _ in
                if selected == nil, model.trendingResults[.bilibili] != nil,
                   model.trendingResults[current]?.words.isEmpty == false { selected = current }
            }

            if let result = model.trendingResults[current], !result.words.isEmpty {
                let words = Array(result.words.prefix(expanded ? result.words.count : 8))
                VStack(spacing: 0) {
                    if result.failed {
                        InlineNotice(text: "刷新失败，暂时显示上次的热搜", kind: .warning)
                            .padding(.horizontal, 12).padding(.top, 10)
                    }
                    ForEach(Array(words.enumerated()), id: \.element.id) { index, entry in
                        if index > 0 { Divider().overlay(theme.separator).padding(.leading, 53) }
                        rankRow(index, entry)
                    }
                    if result.words.count > 8 {
                        Divider()
                        Button {
                            expanded.toggle()
                        } label: {
                            Label(expanded ? "收起" : "查看全部", systemImage: expanded ? "chevron.up" : "chevron.down")
                                .font(.subheadline.weight(.medium))
                                .frame(maxWidth: .infinity, minHeight: Metrics.minTap)
                        }
                    }
                }
                .padding(.vertical, 3)
                .background(theme.surface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(theme.separator, lineWidth: 0.6))
            } else if model.trendingLoading {
                LoadingRow(text: "正在获取热搜…")
            } else {
                EmptyStateView(systemImage: "wifi.exclamationmark", title: "\(current.displayName)热搜暂不可用",
                               message: "仍可输入关键词搜索。", actionTitle: "重试",
                               action: { Task { await model.refreshTrending() } })
            }
        }
    }

    private func rankRow(_ index: Int, _ entry: TrendingWord) -> some View {
        let color = index == 0 ? theme.danger : index < 3 ? theme.warning : theme.textTertiary
        return Button {
            onPick(entry.word)
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(String(format: "%02d", index + 1))
                    .monospacedDigit()
                    .font(.system(.subheadline, design: .rounded, weight: index < 3 ? .heavy : .medium))
                    .foregroundStyle(color)
                    .frame(minWidth: 25, alignment: .leading)
                Text(entry.word)
                    .font(.body)
                    .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                    .multilineTextAlignment(.leading)
                    .foregroundStyle(theme.textPrimary)
                Spacer(minLength: 0)
                if let heat = entry.heat, heat > 0, !typeSize.isAccessibilitySize {
                    Text(MetricFormatter.compact(heat))
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(theme.textTertiary)
                        .fixedSize()
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 13)
            .frame(minHeight: 50)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("第\(index + 1)名，\(entry.word)")
        .accessibilityHint("按当前勾选的平台搜索")
        .accessibilityIdentifier("hotword.\(index)")
    }
}

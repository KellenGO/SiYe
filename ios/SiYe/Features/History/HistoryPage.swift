// 四野 iOS —— 观看历史。
//
// 打开阅读或开始播放才记历史；只记本机，可单条删除或清空。
// 与收藏完全分开：历史不因为收藏而保留，收藏也不会写历史。

import SwiftUI
import SiYeCore

struct HistoryPage: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var preferences: AppPreferences
    @Environment(\.theme) private var theme
    @Environment(\.openAccounts) private var openAccounts

    @State private var detailItem: SearchItem?
    @State private var readingItem: SearchItem?
    @State private var confirmClear = false
    @State private var platformFilter: Platform?
    @State private var searchText = ""

    private var entries: [HistoryEntry] {
        let keyword = TextClean.normalizeForMatch(searchText.trimmingCharacters(in: .whitespaces))
        return model.librarySnapshot.history.filter { entry in
            if let platformFilter, entry.item.platform != platformFilter { return false }
            guard !keyword.isEmpty else { return true }
            let haystack = TextClean.normalizeForMatch(
                [entry.item.title, entry.item.author ?? "", entry.item.snippet].joined(separator: " ")
            )
            return haystack.contains(keyword)
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                header
                filters
                if entries.isEmpty {
                    ScrollView {
                        EmptyStateView(
                            systemImage: "clock.arrow.circlepath",
                            title: model.librarySnapshot.history.isEmpty ? "还没有观看记录" : "没有匹配的记录",
                            message: model.librarySnapshot.history.isEmpty
                                ? "打开搜索结果里的正文或视频后，这里会自动记录。记录只保留在这台设备。"
                                : "换个平台筛选或清空搜索词再试。"
                        )
                    }
                } else {
                    ScrollView {
                        LazyVStack(spacing: 10) {
                            ForEach(entries) { entry in
                                historyRow(entry)
                            }
                        }
                        .padding(.horizontal, Metrics.screenPadding)
                        .padding(.top, 6)
                        .padding(.bottom, 28)
                    }
                }
            }
            .background(theme.background.ignoresSafeArea())
            .navigationBarHidden(true)
            .sheet(item: $detailItem) { item in
                ItemDetailSheet(item: item, onOpenReading: {
                    detailItem = nil
                    readingItem = item
                })
                .environmentObject(model)
                .environmentObject(preferences)
                .environment(\.theme, theme)
                .environment(\.openAccounts, openAccounts)
            }
            .navigationDestination(item: $readingItem) { item in
                ReadingView(target: ReadingTarget(item: item))
            }
            .confirmationDialog("清空全部观看历史？", isPresented: $confirmClear, titleVisibility: .visible) {
                Button("清空历史", role: .destructive) {
                    try? model.library.clearHistory()
                    model.toast = ToastMessage(text: "已清空观看历史", kind: .info)
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("只会清除本机的观看记录，不影响收藏与平台数据。")
            }
        }
    }

    private var header: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 2) {
                Text("历史")
                    .font(Typography.pageTitle)
                    .foregroundStyle(theme.textPrimary)
                Text("本机记录 · \(model.librarySnapshot.history.count) 条")
                    .font(.system(size: 12))
                    .foregroundStyle(theme.textTertiary)
            }
            Spacer()
            if !model.librarySnapshot.history.isEmpty {
                Button {
                    confirmClear = true
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(theme.danger)
                        .frame(width: 40, height: 40)
                        .background(theme.danger.opacity(0.10), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清空观看历史")
            }
        }
        .padding(.horizontal, Metrics.screenPadding)
        .padding(.top, 8)
        .padding(.bottom, 8)
    }

    private var filters: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 13))
                    .foregroundStyle(theme.textTertiary)
                TextField("在本机历史中查找", text: $searchText)
                    .font(.system(size: 14))
                    .foregroundStyle(theme.textPrimary)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(theme.textTertiary)
                            .frame(width: 28, height: 28)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 42)
            .background(theme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(theme.separator, lineWidth: 0.5)
            )

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ChipButton(title: "全部", isSelected: platformFilter == nil) {
                        platformFilter = nil
                    }
                    ForEach(Platform.allCases) { platform in
                        ChipButton(title: platform.displayName,
                                  isSelected: platformFilter == platform,
                                  tint: theme.platformColor(platform)) {
                            platformFilter = platformFilter == platform ? nil : platform
                        }
                    }
                }
                .padding(.vertical, 2)
            }
        }
        .padding(.horizontal, Metrics.screenPadding)
        .padding(.bottom, 8)
    }

    private func historyRow(_ entry: HistoryEntry) -> some View {
        let item = entry.item
        return Button {
            if item.contentType.supportsInAppReading {
                readingItem = item
            } else {
                detailItem = item
            }
        } label: {
            HStack(alignment: .top, spacing: 12) {
                RemoteCover(url: URLSafety.httpsURL(item.coverURL, allowedHosts: coverHosts(for: item)),
                            platform: item.platform,
                            aspectRatio: 16.0 / 10.0,
                            cornerRadius: 10)
                    .frame(width: 96)
                VStack(alignment: .leading, spacing: 5) {
                    Text(item.title)
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundStyle(theme.textPrimary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    HStack(spacing: 6) {
                        PlatformBadge(platform: item.platform, compact: true)
                        Text("·").foregroundStyle(theme.textTertiary)
                        Text(RelativeTime.text(from: entry.visitedAt))
                            .font(.system(size: 11.5))
                            .foregroundStyle(theme.textTertiary)
                    }
                }
                Spacer(minLength: 4)
                Button {
                    try? model.library.removeHistory(item)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(theme.textTertiary)
                        .frame(width: 30, height: 30)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("从历史中移除")
            }
            .padding(12)
            .background(theme.surface, in: RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous)
                    .strokeBorder(theme.separator.opacity(0.8), lineWidth: 0.5)
            )
            .contentShape(RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func coverHosts(for item: SearchItem) -> [String] {
        switch item.platform {
        case .bilibili: ["hdslb.com", "bilibili.com"]
        case .zhihu: ["zhimg.com", "zhihu.com"]
        case .xhs: ["xhscdn.com"]
        case .douyin: DouyinWebParser.mediaHosts
        }
    }
}

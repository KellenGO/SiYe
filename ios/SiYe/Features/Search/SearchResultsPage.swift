// 四野 iOS —— 搜索结果页。
//
// 一屏里依次是：搜索条（可改词重搜）→ 平台状态条（边搜边亮）→ 排序与筛选
// → 分组结果。四个平台谁先回来谁先显示；某个平台失败时在状态条里说明原因
// 并给出「重试 / 去登录」入口，不把整页变成错误页。

import SwiftUI
import SiYeCore

struct SearchResultsPage: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var preferences: AppPreferences
    @Environment(\.theme) private var theme
    @Environment(\.openAccounts) private var openAccounts

    let onBackToHome: () -> Void
    let onOpenReading: (SearchItem) -> Void

    @State private var query = ""
    @FocusState private var searchFocused: Bool
    @State private var filterText = ""
    @State private var exclusionText = ""
    @State private var contentFilter: ResultFilter.Format = .all
    @State private var showFilters = false
    @State private var detailItem: SearchItem?
    @State private var pendingRemove: SearchItem?
    @State private var activePlatformFilter: Platform?
    /// 已展开「查看全部来源」的分组。
    @State private var expandedGroups = Set<String>()

    private var snapshot: SearchSnapshot { model.searchSnapshot }

    private var filter: ResultFilter {
        ResultFilter(platform: activePlatformFilter, format: contentFilter, text: filterText, excluding: exclusionText)
    }

    private func clearFilters() {
        activePlatformFilter = nil
        filterText = ""
        exclusionText = ""
        contentFilter = .all
    }

    var body: some View {
        let filteredGroups = filter.apply(to: snapshot.groups)
        VStack(spacing: 0) {
            header
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    platformStatusRow
                    if !snapshot.failedPlatforms.isEmpty && (!snapshot.results.isEmpty || snapshot.isRunning) {
                        failureState(snapshot.failedPlatforms)
                    }
                    if !snapshot.isTerminal || !snapshot.results.isEmpty {
                        controls(visibleCount: filteredGroups.count)
                    }
                    if snapshot.isRunning && snapshot.results.isEmpty {
                        searchingPlaceholder
                    } else if filteredGroups.isEmpty {
                        emptyState
                    } else {
                        resultList(filteredGroups)
                    }
                    if snapshot.isTerminal && (!snapshot.results.isEmpty || !snapshot.platformsForNextPage.isEmpty) {
                        footerActions
                    }
                }
                .padding(.horizontal, Metrics.screenPadding)
                .padding(.top, 8)
                .padding(.bottom, 96)
            }
            .id(snapshot.keyword)
            .scrollDismissesKeyboard(.immediately)
        }
        .background(theme.background.ignoresSafeArea())
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
        .onAppear {
            if query.isEmpty { query = snapshot.keyword }
        }
        .onChange(of: snapshot.keyword) { _, newValue in
            query = newValue
            clearFilters()
            showFilters = false
            expandedGroups.removeAll()
        }
        .sheet(item: $detailItem) { item in
            ItemDetailSheet(item: item, onOpenReading: {
                detailItem = nil
                onOpenReading(item)
            })
            .environmentObject(model)
            .environmentObject(preferences)
            .environment(\.theme, theme)
            .environment(\.openAccounts, openAccounts)
        }
        .confirmationDialog(
            "取消收藏这条内容？",
            isPresented: Binding(get: { pendingRemove != nil }, set: { if !$0 { pendingRemove = nil } }),
            titleVisibility: .visible,
            presenting: pendingRemove
        ) { item in
            Button("取消收藏", role: .destructive) {
                model.removeFavorite(item)
                pendingRemove = nil
            }
            Button("保留", role: .cancel) { pendingRemove = nil }
        } message: { item in
            Text(model.removalMessage(for: item))
        }
    }

    // MARK: 顶栏

    private var header: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                Button(action: onBackToHome) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(theme.textPrimary)
                        .frame(width: 36, height: 36)
                        .background(theme.surface, in: Circle())
                        .overlay(Circle().strokeBorder(theme.separator, lineWidth: 0.5))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("返回首页")

                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(theme.textTertiary)
                    TextField("搜索关键词", text: $query)
                        .font(.system(size: 15.5))
                        .foregroundStyle(theme.textPrimary)
                        .focused($searchFocused)
                        .submitLabel(.search)
                        .onSubmit {
                            searchFocused = false
                            model.search(keyword: query)
                        }
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                }
                .padding(.horizontal, 12)
                .frame(height: 40)
                .background(theme.surfaceSecondary, in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                if snapshot.isRunning {
                    Button {
                        model.cancelSearch()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(theme.textSecondary)
                            .frame(width: 36, height: 36)
                            .background(theme.surface, in: Circle())
                            .overlay(Circle().strokeBorder(theme.separator, lineWidth: 0.5))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("取消搜索")
                }
            }
        }
        .padding(.horizontal, Metrics.screenPadding)
        .padding(.vertical, 8)
        .background(theme.background)
        .overlay(alignment: .bottom) {
            Divider().overlay(theme.separator.opacity(0.6))
        }
    }

    // MARK: 平台状态条

    private var platformStatusRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(snapshot.platforms) { platform in
                    platformStatusChip(platform)
                }
            }
            .padding(.vertical, 2)
        }
    }

    private func platformStatusChip(_ platform: Platform) -> some View {
        let state = snapshot.states[platform] ?? PlatformSearchState(platform: platform)
        let isFiltering = activePlatformFilter == platform
        return Button {
            if state.status == .failed && state.items.isEmpty {
                if state.failure?.kind == .loginRequired || state.failure?.kind == .challenge {
                    openAccounts(platform)
                } else {
                    model.refreshPlatform(platform)
                }
            } else {
                activePlatformFilter = isFiltering ? nil : platform
            }
        } label: {
            HStack(spacing: 6) {
                statusIcon(state)
                Text(platform.displayName)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(isFiltering ? theme.platformColor(platform) : theme.textPrimary)
                Text(statusText(state))
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(theme.textTertiary)
                if state.status == .failed {
                    Image(systemName: state.failure?.kind == .loginRequired || state.failure?.kind == .challenge
                          ? "person.crop.circle" : "arrow.clockwise")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(theme.brand)
                }
            }
            .padding(.horizontal, 10)
            .frame(minHeight: 36)
            .background(
                isFiltering ? theme.platformSoft(platform) : theme.surface,
                in: Capsule(style: .continuous)
            )
            .overlay(
                Capsule(style: .continuous)
                    .strokeBorder(isFiltering ? theme.platformColor(platform).opacity(0.5) : theme.separator, lineWidth: 0.6)
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(platform.displayName)，\(statusText(state))")
    }

    @ViewBuilder
    private func statusIcon(_ state: PlatformSearchState) -> some View {
        switch state.status {
        case .pending:
            Circle().fill(theme.textTertiary.opacity(0.4)).frame(width: 7, height: 7)
        case .running:
            ProgressView().scaleEffect(0.55).frame(width: 12, height: 12)
        case .succeeded:
            Circle().fill(theme.ok).frame(width: 7, height: 7)
        case .empty:
            Circle().fill(theme.textTertiary).frame(width: 7, height: 7)
        case .failed:
            Image(systemName: "exclamationmark.circle.fill")
                .font(.system(size: 11))
                .foregroundStyle(failureColor(state.failure))
        }
    }

    private func failureColor(_ failure: PlatformError?) -> Color {
        switch failure?.kind {
        case .loginRequired: theme.warning
        case .challenge, .rateLimited: theme.warning
        case .network: theme.textTertiary
        default: theme.danger
        }
    }

    private func statusText(_ state: PlatformSearchState) -> String {
        switch state.status {
        case .pending: "等待"
        case .running: "搜索中"
        case .succeeded: "\(state.resultCount) 条"
        case .empty: "无结果"
        case .failed: state.failure?.kind == .cancelled ? "已停止" : (state.items.isEmpty ? "未完成" : "保留 \(state.items.count) 条")
        }
    }

    // MARK: 控制区

    private func controls(visibleCount: Int) -> some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                // 排序
                Menu {
                    ForEach(SearchSortMode.allCases, id: \.self) { mode in
                        Button {
                            model.setSortMode(mode)
                        } label: {
                            if preferences.sortMode == mode {
                                Label(mode.displayName, systemImage: "checkmark")
                            } else {
                                Text(mode.displayName)
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.up.arrow.down")
                            .font(.system(size: 11, weight: .semibold))
                        Text(preferences.sortMode.displayName)
                            .font(.system(size: 13, weight: .semibold))
                        Image(systemName: "chevron.down")
                            .font(.system(size: 9, weight: .bold))
                    }
                    .foregroundStyle(theme.textPrimary)
                    .padding(.horizontal, 12)
                    .frame(height: 36)
                    .background(theme.surface, in: Capsule(style: .continuous))
                    .overlay(Capsule(style: .continuous).strokeBorder(theme.separator, lineWidth: 0.6))
                }
                .accessibilityLabel("排序方式：\(preferences.sortMode.displayName)")

                Spacer()

                Text(hasActiveFilters ? "\(visibleCount) / \(snapshot.groups.count) 条" : "\(visibleCount) 条结果")
                    .font(.system(size: 12.5))
                    .foregroundStyle(theme.textTertiary)

                Button {
                    withAnimation(.easeInOut(duration: 0.18)) { showFilters.toggle() }
                } label: {
                    Image(systemName: showFilters ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(showFilters || hasActiveFilters ? theme.brand : theme.textSecondary)
                        .frame(width: 36, height: 36)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("筛选")
            }

            if showFilters {
                filterPanel
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }

    private var hasActiveFilters: Bool {
        filter.isActive
    }

    private var filterPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 13))
                    .foregroundStyle(theme.textTertiary)
                TextField("结果中查找，用空格分开", text: $filterText)
                    .accessibilityIdentifier("filterTerms")
                    .font(.system(size: 14))
                    .foregroundStyle(theme.textPrimary)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                if !filterText.isEmpty {
                    Button {
                        filterText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(theme.textTertiary)
                            .frame(width: 28, height: 28)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("清空结果内查找")
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 40)
            .background(theme.surfaceSecondary, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            HStack(spacing: 8) {
                Image(systemName: "minus.circle")
                    .font(.footnote)
                    .foregroundStyle(theme.textTertiary)
                TextField("排除词，用空格分开", text: $exclusionText)
                    .font(.subheadline)
                    .foregroundStyle(theme.textPrimary)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .accessibilityIdentifier("excludeTerms")
                if !exclusionText.isEmpty {
                    Button { exclusionText = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(theme.textTertiary)
                            .frame(width: 32, height: 44)
                    }
                    .accessibilityLabel("清空排除词")
                }
            }
            .padding(.horizontal, 10)
            .frame(minHeight: 44)
            .background(theme.surfaceSecondary, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            HStack(spacing: 8) {
                ForEach(ResultFilter.Format.allCases) { filter in
                    ChipButton(title: filter.label, isSelected: contentFilter == filter) {
                        contentFilter = filter
                    }
                }
                Spacer()
                if hasActiveFilters {
                    Button("重置", action: clearFilters)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(theme.brand)
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(12)
        .background(theme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(theme.separator, lineWidth: 0.5)
        )
    }

    // MARK: 占位与空状态

    private var searchingPlaceholder: some View {
        VStack(spacing: 8) {
            ForEach(0..<3, id: \.self) { _ in
                SkeletonCard()
            }
            HStack(spacing: 8) {
                ProgressView().scaleEffect(0.8)
                Text("正在同时搜索 \(snapshot.platforms.map(\.displayName).joined(separator: " / "))…")
                    .font(.system(size: 13))
                    .foregroundStyle(theme.textSecondary)
            }
            .padding(.top, 4)
        }
    }

    private var emptyState: some View {
        let failed = snapshot.failedPlatforms
        if !failed.isEmpty && snapshot.results.isEmpty {
            return AnyView(failureState(failed))
        }
        if hasActiveFilters && !snapshot.results.isEmpty {
            return AnyView(EmptyStateView(
                systemImage: "line.3.horizontal.decrease.circle",
                title: "当前筛选下没有匹配",
                message: "可以清空结果内查找或切换平台筛选，已搜到的结果不会被删除。",
                actionTitle: "清除筛选",
                action: clearFilters
            ))
        }
        return AnyView(EmptyStateView(
            systemImage: "magnifyingglass",
            title: "没有找到相关结果",
            message: "换个关键词，或减少勾选的平台再试；也可以稍后点「刷新结果」重搜。",
            actionTitle: "重搜一次",
            action: { model.refreshResults() }
        ))
    }

    private func failureState(_ failed: [Platform]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(failed, id: \.self) { platform in
                let failure = snapshot.states[platform]?.failure
                let login = failure?.kind == .loginRequired || failure?.kind == .challenge
                HStack(spacing: 10) {
                    PlatformGlyph(platform: platform, size: 24)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(platform.displayName)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(theme.textPrimary)
                        Text(failure?.userMessage ?? "未返回结果")
                            .font(.footnote)
                            .foregroundStyle(theme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                    if login {
                        Button(failure?.kind == .challenge ? "去验证" : "去登录") {
                            openAccounts(platform)
                        }
                        .font(.subheadline.weight(.semibold))
                        .fixedSize()
                        .frame(minHeight: 44)
                    }
                    Button {
                        model.refreshPlatform(platform)
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("重试\(platform.displayName)")
                    .accessibilityIdentifier("retry-\(platform.rawValue)")
                }
                .buttonStyle(.plain)
                .foregroundStyle(theme.brand)
                .padding(.leading, 12)
                .padding(.vertical, 6)
                .background(theme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
        }
    }

    // MARK: 结果列表

    private func resultList(_ filteredGroups: [ResultGroup]) -> some View {
        LazyVStack(alignment: .leading, spacing: 10) {
            ForEach(filteredGroups) { group in
                VStack(spacing: 8) {
                    ResultCard(
                        group: group,
                        onTap: { open(group.representative) },
                        onToggleFavorite: { toggleFavorite(group.representative) },
                        onToggleLater: { model.toggleWatchLater(group.representative) },
                        onShowDetail: { detailItem = group.representative }
                    )
                    if group.isCrossPlatform {
                        let expanded = expandedGroups.contains(group.id)
                        VStack(spacing: 0) {
                            Button {
                                if expanded {
                                    expandedGroups.remove(group.id)
                                } else {
                                    expandedGroups.insert(group.id)
                                }
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: "square.stack.3d.up")
                                        .font(.system(size: 11, weight: .semibold))
                                    Text("\(group.sourceCount) 个平台版本")
                                        .font(.system(size: 12, weight: .semibold))
                                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                                        .font(.system(size: 9, weight: .bold))
                                }
                                .foregroundStyle(theme.brand)
                                .padding(.vertical, 8)
                                .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.plain)
                            if expanded {
                                ForEach(group.sources) { source in
                                    Divider().overlay(theme.separator)
                                    HStack(spacing: 8) {
                                        PlatformBadge(platform: source.platform)
                                        Text(source.title)
                                            .font(.system(size: 13.5))
                                            .foregroundStyle(theme.textPrimary)
                                            .lineLimit(2)
                                        Spacer(minLength: 4)
                                        Button {
                                            open(source)
                                        } label: {
                                            Image(systemName: "chevron.right")
                                                .font(.system(size: 11, weight: .semibold))
                                                .foregroundStyle(theme.textTertiary)
                                                .frame(width: 32, height: 32)
                                        }
                                        .buttonStyle(.plain)
                                        .accessibilityLabel("打开 \(source.platform.displayName) 版本")
                                    }
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 6)
                                }
                            }
                        }
                        .background(theme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(theme.separator.opacity(0.7), lineWidth: 0.5)
                        )
                    }
                }
            }
        }
    }

    private var footerActions: some View {
        HStack(spacing: 10) {
            if !snapshot.platformsForNextPage.isEmpty {
                SecondaryButton(title: "加载更多", systemImage: "arrow.down.circle") {
                    model.loadMore()
                }
                .accessibilityIdentifier("loadMoreResults")
            } else if !snapshot.groups.isEmpty {
                Text("已显示全部可用结果")
                    .font(.footnote)
                    .foregroundStyle(theme.textSecondary)
            }
            SecondaryButton(title: "刷新结果", systemImage: "arrow.clockwise") {
                model.refreshResults()
            }
            Spacer()
        }
        .padding(.top, 6)
    }

    private func open(_ item: SearchItem) {
        if item.supportsInAppReading {
            onOpenReading(item)
        } else {
            // B站视频没有站内正文：先看详情（封面、指标、原文入口）。
            detailItem = item
        }
    }

    private func toggleFavorite(_ item: SearchItem) {
        if model.library.isFavorite(item) {
            pendingRemove = item
        } else {
            model.toggleFavorite(item)
        }
    }
}

/// 骨架占位卡。
struct SkeletonCard: View {
    @Environment(\.theme) private var theme
    @State private var shimmer = false

    var body: some View {
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(theme.surfaceSecondary)
                .frame(width: 110, height: 72)
            VStack(alignment: .leading, spacing: 8) {
                RoundedRectangle(cornerRadius: 5).fill(theme.surfaceSecondary).frame(height: 14)
                RoundedRectangle(cornerRadius: 5).fill(theme.surfaceSecondary).frame(height: 12).padding(.trailing, 40)
                RoundedRectangle(cornerRadius: 5).fill(theme.surfaceSecondary).frame(width: 90, height: 10)
            }
        }
        .padding(12)
        .background(theme.surface, in: RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous))
        .opacity(shimmer ? 0.55 : 1)
        .animation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true), value: shimmer)
        .onAppear { shimmer = true }
    }
}

/// 结果卡片。
struct ResultCard: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.theme) private var theme
    let group: ResultGroup
    let onTap: () -> Void
    let onToggleFavorite: () -> Void
    let onToggleLater: () -> Void
    let onShowDetail: () -> Void

    private var item: SearchItem { group.representative }
    private var isFavorite: Bool { model.library.isFavorite(item) }
    private var isLater: Bool { model.library.isWatchLater(item) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: onTap) {
                HStack(alignment: .top, spacing: 12) {
                    RemoteCover(url: URLSafety.httpsURL(item.coverURL, allowedHosts: coverHosts),
                                platform: item.platform,
                                aspectRatio: 16.0 / 10.0,
                                cornerRadius: 10)
                        .frame(width: 112)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(item.title)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(theme.textPrimary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                        if !item.snippet.isEmpty {
                            Text(item.snippet)
                                .font(.system(size: 12.5))
                                .foregroundStyle(theme.textSecondary)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                        }
                        HStack(spacing: 6) {
                            PlatformBadge(platform: item.platform, compact: true)
                            if let author = item.author, !author.isEmpty {
                                Text("·")
                                    .foregroundStyle(theme.textTertiary)
                                Text(author)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(theme.textTertiary)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 4)
                            if let duration = item.durationText {
                                Text(duration)
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(theme.textSecondary)
                                    .monospacedDigit()
                            }
                        }
                        Text(metricLine)
                            .font(.system(size: 11.5))
                            .foregroundStyle(theme.textTertiary)
                            .lineLimit(1)
                    }
                }
                .padding(12)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Divider().overlay(theme.separator.opacity(0.7))

            HStack(spacing: 0) {
                actionButton(
                    title: item.supportsInAppReading ? "阅读" : "详情",
                    icon: item.supportsInAppReading ? "book" : "info.circle",
                    isActive: false,
                    action: item.supportsInAppReading ? onTap : onShowDetail
                )
                actionButton(
                    title: isFavorite ? "已收藏" : "收藏",
                    icon: isFavorite ? "star.fill" : "star",
                    isActive: isFavorite,
                    action: onToggleFavorite
                )
                actionButton(
                    title: isLater ? "已稍后" : "稍后看",
                    icon: isLater ? "clock.fill" : "clock",
                    isActive: isLater,
                    action: onToggleLater
                )
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 2)
        }
        .background(theme.surface, in: RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous)
                .strokeBorder(theme.separator.opacity(0.8), lineWidth: 0.5)
        )
    }

    private var coverHosts: [String] {
        switch item.platform {
        case .bilibili: ["hdslb.com", "bilibili.com"]
        case .zhihu: ["zhimg.com", "zhihu.com"]
        case .xhs: ["xhscdn.com"]
        case .douyin: DouyinWebParser.mediaHosts
        }
    }

    private var metricLine: String {
        var parts: [String] = []
        for key in [MetricKey.viewCount, .likeCount, .commentCount, .collectCount] {
            if let value = item.metrics[key.rawValue], value > 0 {
                parts.append("\(key.displayName) \(MetricFormatter.compact(value))")
            }
        }
        if let published = item.publishedText {
            parts.append(published)
        }
        return parts.isEmpty ? (item.contentType.displayName) : parts.joined(separator: " · ")
    }

    private func actionButton(title: String, icon: String, isActive: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .semibold))
                Text(title)
                    .font(.system(size: 12.5, weight: .medium))
            }
            .foregroundStyle(isActive ? theme.brand : theme.textSecondary)
            .frame(maxWidth: .infinity, minHeight: 40)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

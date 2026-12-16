import SwiftUI
import SiYeCore

struct SearchResultsPage: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var preferences: AppPreferences
    @Environment(\.theme) private var theme
    @Environment(\.openAccounts) private var openAccounts
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.horizontalSizeClass) private var widthClass
    let onBackToHome: () -> Void
    let onOpenReading: (SearchItem) -> Void

    @State private var query = ""
    @FocusState private var searchFocused: Bool
    @State private var filterText = ""
    @State private var exclusionText = ""
    @State private var contentFilter: ResultFilter.Format = .all
    @State private var showFilters = false
    @State private var detailItem: SearchItem?
    @State private var activePlatformFilter: Platform?
    @State private var expandedGroups = Set<String>()

    private var snapshot: SearchSnapshot { model.searchSnapshot }
    private var grid: Bool { preferences.usesGridLayout && !typeSize.isAccessibilitySize }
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
        let groups = filter.apply(to: snapshot.groups)
        VStack(spacing: 0) {
            header
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    platformStatusRow
                    if !snapshot.failedPlatforms.isEmpty {
                        failureState(snapshot.failedPlatforms)
                    }
                    if !snapshot.results.isEmpty {
                        controls(visibleCount: groups.count)
                    }
                    if !groups.isEmpty {
                        resultList(groups)
                    } else if !snapshot.results.isEmpty && filter.isActive {
                        EmptyStateView(systemImage: "line.3.horizontal.decrease.circle", title: "没有符合筛选条件的内容",
                                       actionTitle: "清除筛选", action: clearFilters)
                    } else if snapshot.isTerminal && snapshot.failedPlatforms.isEmpty {
                        EmptyStateView(systemImage: "magnifyingglass", title: "没有找到相关内容",
                                       actionTitle: "修改关键词", action: { searchFocused = true })
                    }
                    if snapshot.isRunning {
                        LoadingRow(text: snapshot.results.isEmpty ? "正在搜索…" : "正在加载…")
                    } else if !snapshot.results.isEmpty || !snapshot.platformsForNextPage.isEmpty {
                        footerActions
                    }
                }
                .padding(.horizontal, Metrics.screenPadding)
                .padding(.vertical, 12)
                .frame(maxWidth: 810)
                .frame(maxWidth: .infinity)
            }
            .id(snapshot.keyword)
            .scrollDismissesKeyboard(.immediately)
        }
        .background(theme.background.ignoresSafeArea())
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
        .onAppear { if query.isEmpty { query = snapshot.keyword } }
        .onChange(of: snapshot.keyword) { _, value in
            query = value
            clearFilters()
            showFilters = false
            expandedGroups.removeAll()
        }
        .sheet(item: $detailItem) { item in
            ItemDetailSheet(item: item, onOpenReading: {
                detailItem = nil
                onOpenReading(item)
            })
        }
    }

    private var header: some View {
        HStack(spacing: 6) {
            Button(action: onBackToHome) {
                Image(systemName: "chevron.backward")
                    .font(.headline)
                    .frame(width: 44, height: 44)
                    .background(theme.surface, in: Circle())
            }
            .accessibilityLabel("返回搜索首页")
            .accessibilityIdentifier("backToSearch")

            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(theme.textSecondary)
                TextField("搜索关键词", text: $query)
                    .focused($searchFocused)
                    .submitLabel(.search)
                    .onSubmit(submit)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .accessibilityIdentifier("resultsQuery")
                if !query.isEmpty && searchFocused {
                    Button { query = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(theme.textTertiary)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("清空关键词")
                }
            }
            .padding(.leading, 14)
            .padding(.trailing, 6)
            .frame(minHeight: 46)
            .background(theme.surface, in: Capsule())
            .overlay { Capsule().strokeBorder(searchFocused ? theme.brand : theme.separator, lineWidth: 1) }
            if searchFocused || query != snapshot.keyword {
                Button("搜索", action: submit)
                    .foregroundStyle(theme.brand)
                    .frame(minWidth: 44, minHeight: 44)
                    .accessibilityIdentifier("resubmitQuery")
            } else if snapshot.isRunning {
                Button("停止") { model.cancelSearch() }
                    .frame(minWidth: 44, minHeight: 44)
                    .accessibilityIdentifier("stopSearch")
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(theme.textPrimary)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    private func submit() {
        if model.search(keyword: query) {
            query = model.searchSnapshot.keyword
            searchFocused = false
        }
    }

    private var platformStatusRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(snapshot.platforms) { platform in
                    platformChip(snapshot.states[platform] ?? PlatformSearchState(platform: platform))
                }
            }
        }
    }

    private func platformChip(_ state: PlatformSearchState) -> some View {
        let platform = state.platform
        let selected = activePlatformFilter == platform
        return Button {
            if selected {
                activePlatformFilter = nil
            } else if state.status == .failed && state.items.isEmpty {
                if state.failure?.kind == .loginRequired || state.failure?.kind == .challenge {
                    openAccounts(platform)
                } else {
                    model.refreshPlatform(platform)
                }
            } else {
                activePlatformFilter = platform
            }
        } label: {
            HStack(spacing: 6) {
                PlatformGlyph(platform: platform, size: 19)
                Text(platform.displayName).font(.subheadline.weight(.medium))
                if state.status == .running {
                    ProgressView().controlSize(.small)
                } else {
                    Text(statusText(state)).font(.caption).monospacedDigit()
                }
                if selected { Image(systemName: "xmark").font(.caption2.bold()) }
            }
            .foregroundStyle(selected ? theme.brand : theme.textPrimary)
            .padding(.horizontal, 12)
            .frame(minHeight: 40)
            .background(selected ? theme.brandSoft : theme.surface, in: Capsule())
            .overlay { Capsule().strokeBorder(selected ? theme.brand : theme.separator, lineWidth: 0.8) }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(platform.displayName)，\(statusText(state))")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("source.\(platform.rawValue)")
    }

    private func statusText(_ state: PlatformSearchState) -> String {
        switch state.status {
        case .pending: "等待"
        case .running: "搜索中"
        case .succeeded: "\(state.resultCount)"
        case .empty: "无结果"
        case .failed: state.failure?.kind == .cancelled ? "已停止" : (state.items.isEmpty ? "未完成" : "保留 \(state.items.count) 条")
        }
    }

    private func controls(visibleCount: Int) -> some View {
        VStack(spacing: 8) {
            HStack(spacing: 4) {
                Menu {
                    Picker("排序", selection: Binding(get: { preferences.sortMode }, set: { model.setSortMode($0) })) {
                        ForEach(SearchSortMode.allCases, id: \.self) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Text(preferences.sortMode.displayName).font(.subheadline.weight(.semibold))
                        Image(systemName: "chevron.down").font(.caption.bold())
                    }
                    .foregroundStyle(theme.textPrimary)
                    .frame(minHeight: 44)
                }
                .accessibilityLabel("排序，\(preferences.sortMode.displayName)")
                .accessibilityIdentifier("sortResults")
                Spacer(minLength: 2)
                Text(filter.isActive ? "\(visibleCount) / \(snapshot.groups.count) 条" : "\(visibleCount) 条")
                    .font(.footnote)
                    .monospacedDigit()
                    .foregroundStyle(theme.textSecondary)
                Button { showFilters.toggle() } label: {
                    Image(systemName: showFilters || filter.isActive ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                        .foregroundStyle(showFilters || filter.isActive ? theme.brand : theme.textSecondary)
                        .font(.title3)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(showFilters ? "收起筛选" : "筛选")
                .accessibilityValue(filter.isActive ? "已启用" : "未启用")
                .accessibilityIdentifier("toggleFilters")
                if !typeSize.isAccessibilitySize {
                    Button { preferences.usesGridLayout.toggle() } label: {
                        Image(systemName: grid ? "list.bullet" : "square.grid.2x2")
                            .font(.body.weight(.medium))
                            .foregroundStyle(theme.textSecondary)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel(grid ? "切换列表" : "切换网格")
                    .accessibilityIdentifier("toggleLayout")
                }
            }
            .buttonStyle(.plain)
            if showFilters { filterPanel }
        }
    }

    private var filterPanel: some View {
        VStack(spacing: 10) {
            termField("包含词，用空格分开", icon: "magnifyingglass", value: $filterText, id: "filterTerms")
            termField("排除词，用空格分开", icon: "minus.circle", value: $exclusionText, id: "excludeTerms")
            HStack {
                Picker("内容类型", selection: $contentFilter) {
                    ForEach(ResultFilter.Format.allCases) { kind in
                        Text(kind.label).tag(kind)
                    }
                }
                .pickerStyle(.segmented)
                Button("重置", action: clearFilters)
                    .font(.subheadline.weight(.medium))
                    .frame(minWidth: 44, minHeight: 44)
                    .disabled(!filter.isActive)
                    .accessibilityIdentifier("resetFilters")
            }
        }
        .padding(12)
        .background(theme.surface, in: RoundedRectangle(cornerRadius: Metrics.cardRadius))
    }

    private func termField(_ label: String, icon: String, value: Binding<String>, id: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon).foregroundStyle(theme.textSecondary)
            TextField(label, text: value)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .accessibilityIdentifier(id)
            if !value.wrappedValue.isEmpty {
                Button { value.wrappedValue = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(theme.textSecondary)
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel(id == "filterTerms" ? "清空包含词" : "清空排除词")
            }
        }
        .font(.subheadline)
        .padding(.leading, 12)
        .padding(.trailing, 4)
        .frame(minHeight: 44)
        .background(theme.surfaceSecondary, in: RoundedRectangle(cornerRadius: 10))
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

    private func resultList(_ groups: [ResultGroup]) -> some View {
        let columns = [GridItem(grid ? .adaptive(minimum: widthClass == .regular ? 198 : 138) : .flexible(), spacing: 10, alignment: .top)]
        return LazyVGrid(columns: columns, alignment: .leading, spacing: 12) {
            ForEach(groups) { group in
                let item = group.representative
                VStack(spacing: 4) {
                    ItemCard(item: item, grid: grid, onOpen: { open(item) })
                    if group.isCrossPlatform { alternateSources(group) }
                }
            }
        }
    }

    private func alternateSources(_ group: ResultGroup) -> some View {
        let expanded = expandedGroups.contains(group.id)
        return VStack(spacing: 0) {
            Button {
                if expanded { expandedGroups.remove(group.id) }
                else { expandedGroups.insert(group.id) }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "square.stack.3d.up")
                    Text("\(group.sourceCount) 个来源")
                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                }
                .font(.footnote.weight(.medium))
                .foregroundStyle(theme.brand)
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
            }
            if expanded {
                ForEach(group.sources) { source in
                    Divider()
                    Button { open(source) } label: {
                        HStack(spacing: 8) {
                            PlatformGlyph(platform: source.platform, size: 20)
                            Text(source.title).font(.subheadline).lineLimit(2)
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.forward").font(.caption)
                        }
                        .foregroundStyle(theme.textPrimary)
                        .padding(.horizontal, 12)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .accessibilityLabel("打开\(source.platform.displayName)版本，\(source.title)")
                }
            }
        }
        .buttonStyle(.plain)
        .background(theme.surface, in: RoundedRectangle(cornerRadius: 12))
    }

    private var footerActions: some View {
        HStack(spacing: 10) {
            if !snapshot.platformsForNextPage.isEmpty {
                SecondaryButton(title: "加载更多", systemImage: "arrow.down.circle") { model.loadMore() }
                    .accessibilityIdentifier("loadMoreResults")
            }
            SecondaryButton(title: "刷新结果", systemImage: "arrow.clockwise") { model.refreshResults() }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 6)
    }

    private func open(_ item: SearchItem) {
        if item.supportsInAppReading { onOpenReading(item) }
        else { detailItem = item }
    }
}

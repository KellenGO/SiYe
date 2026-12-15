import SwiftUI
import SiYeCore

struct SearchHomePage: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var preferences: AppPreferences
    @Environment(\.theme) private var theme
    @Environment(\.dynamicTypeSize) private var typeSize
    let onSearch: (String) -> Void
    let lastKeyword: String
    let onReopenLast: () -> Void

    @State private var query = ""
    @FocusState private var searchFocused: Bool
    @State private var confirmClear = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 21) {
                VStack(spacing: 14) {
                    masthead
                    sourcePicker
                }
                if let error = model.library.loadError {
                    InlineNotice(text: error.userMessage, kind: .warning)
                }
                recentSection
                TrendingBoard { word in submit(word) }
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 32)
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(theme.background.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .refreshable { await model.refreshTrending() }
        .onChange(of: preferences.rememberSearches) { _, remember in
            if !remember { query = "" }
        }
        .onChange(of: lastKeyword) { _, keyword in
            if keyword.isEmpty { query = "" }
        }
        .confirmationDialog("清空最近搜索？", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("清空搜索记录", role: .destructive) {
                if model.changeLibrary("已清空搜索记录", { try model.library.clearSearchHistory() }) {
                    query = ""
                    model.discardSearch()
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("浏览记录和收藏会保留。")
        }
    }

    private var masthead: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 5) {
                Text("四野")
                    .font(.system(.largeTitle, design: .serif, weight: .heavy))
                    .tracking(4)
                    .foregroundStyle(theme.textPrimary)
                    .accessibilityAddTraits(.isHeader)
                Text(Date.now, format: .dateTime.month(.wide).day().weekday(.wide).locale(Locale(identifier: "zh_Hans_CN")))
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(theme.textSecondary)
            }
            .padding(.leading, 5)
            .padding(.vertical, 20)
            .frame(maxWidth: .infinity, minHeight: 112, alignment: .leading)
            searchBox
        }
        .background(alignment: .topTrailing) {
            Landscape()
                .frame(height: 154)
                .mask(LinearGradient(stops: [
                    .init(color: .clear, location: 0), .init(color: .black, location: 0.22),
                    .init(color: .black, location: 0.81), .init(color: .clear, location: 1)
                ], startPoint: .top, endPoint: .bottom))
                .padding(.horizontal, -18)
        }
    }

    private var searchBox: some View {
        let empty = query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return HStack(spacing: 9) {
            Image(systemName: "magnifyingglass")
                .font(.title3.weight(.medium))
                .foregroundStyle(theme.textSecondary)
                .accessibilityHidden(true)
            TextField("搜点感兴趣的", text: $query)
                .font(.body)
                .foregroundStyle(theme.textPrimary)
                .focused($searchFocused)
                .submitLabel(.search)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .onSubmit { submit(query) }
                .accessibilityIdentifier("searchField")
            if !query.isEmpty {
                Button {
                    query = ""
                    searchFocused = true
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(theme.textTertiary)
                        .frame(width: 38, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("清除关键词")
                .buttonStyle(.plain)
            }
            Button {
                if empty { searchFocused = true } else { submit(query) }
            } label: {
                Image(systemName: "arrow.up.right")
                    .font(.title3.weight(.bold))
                    .foregroundStyle(theme.onBrand)
                    .frame(width: 44, height: 44)
                    .background(theme.brand, in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("搜索")
            .accessibilityIdentifier("submitSearch")
        }
        .padding(.leading, 18)
        .padding(.trailing, 8)
        .padding(.vertical, 8)
        .background(theme.surfaceElevated, in: Capsule())
        .overlay(Capsule().strokeBorder(searchFocused ? theme.brand : theme.border.opacity(0.65), lineWidth: searchFocused ? 1.5 : 0.6))
        .shadow(color: theme.textPrimary.opacity(theme.isDark ? 0.02 : 0.08), radius: 10, y: 4)
    }

    private var sourcePicker: some View {
        VStack(spacing: 6) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: typeSize.isAccessibilitySize ? 2 : 4), spacing: 12) {
                ForEach(Platform.allCases) { platform in sourceButton(platform) }
            }
            if preferences.selectedPlatforms.isEmpty {
                HStack {
                    Text("请至少选择一个平台").font(.subheadline).foregroundStyle(theme.warning)
                    Spacer()
                    Button("全选") { preferences.selectedPlatforms = Platform.allCases }
                        .font(.subheadline.weight(.medium))
                        .frame(minHeight: 44)
                }
                .padding(.horizontal, 8)
            }
        }
    }

    private func sourceButton(_ platform: Platform) -> some View {
        let selected = preferences.selectedPlatforms.contains(platform)
        return Button {
            preferences.selectedPlatforms = Platform.allCases.filter {
                $0 == platform ? !selected : preferences.selectedPlatforms.contains($0)
            }
        } label: {
            VStack(spacing: 8) {
                PlatformGlyph(platform: platform, size: 34)
                    .saturation(selected ? 1 : 0.55)
                    .opacity(selected ? 1 : 0.74)
                    .overlay(alignment: .bottomTrailing) {
                        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle(selected ? theme.brand : theme.textTertiary)
                            .background(Circle().fill(theme.background).padding(-2))
                            .offset(x: 6, y: 4)
                    }
                Text(platform.displayName)
                    .font(.subheadline.weight(selected ? .semibold : .regular))
                    .foregroundStyle(selected ? theme.textPrimary : theme.textSecondary)
            }
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(platform.displayName)
        .accessibilityValue(selected ? "已选择" : "未选择")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("source.\(platform.id)")
    }

    @ViewBuilder
    private var recentSection: some View {
        let history = model.librarySnapshot.searchHistory
        if !history.isEmpty || !lastKeyword.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text("最近搜索").font(.headline).foregroundStyle(theme.textPrimary)
                    Spacer()
                    if !history.isEmpty {
                        Button { confirmClear = true } label: {
                            Image(systemName: "trash").frame(width: 44, height: 44)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(theme.textSecondary)
                        .accessibilityLabel("清空搜索记录")
                    }
                }
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        if !lastKeyword.isEmpty {
                            ChipButton(title: String(lastKeyword.prefix(18)), isSelected: true, systemImage: "arrow.uturn.backward", action: onReopenLast)
                                .accessibilityLabel("返回\(lastKeyword)的搜索结果")
                                .accessibilityIdentifier("reopenSearch")
                        }
                        ForEach(history.filter { $0.keyword != lastKeyword }.prefix(8), id: \.keyword) { entry in
                            ChipButton(title: String(entry.keyword.prefix(18)), isSelected: false) {
                                submit(entry.keyword)
                            }
                            .contextMenu {
                                Button("删除记录", systemImage: "trash", role: .destructive) {
                                    model.changeLibrary { try model.library.removeSearchHistory(keyword: entry.keyword) }
                                }
                            }
                        }
                    }
                }
                .scrollIndicators(.hidden)
            }
        }
    }

    private func submit(_ raw: String) {
        let keyword = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else { return }
        query = preferences.rememberSearches ? keyword : ""
        searchFocused = false
        onSearch(keyword)
    }
}

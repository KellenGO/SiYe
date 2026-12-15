// 四野 iOS —— 首页。
//
// 一个关键词 + 要搜的平台 + 排序，就是全部必需操作；其余（热搜、最近搜索）
// 都放在首屏下方，不抢主操作。视觉语言对齐桌面端：浅色画布、白色卡片、
// 品牌色胶囊、平台自身品牌色。

import SwiftUI
import SiYeCore

struct SearchHomePage: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var preferences: AppPreferences
    @Environment(\.theme) private var theme

    let onSearch: (String) -> Void
    let lastKeyword: String
    let onReopenLast: () -> Void

    @State private var query = ""
    @FocusState private var searchFocused: Bool
    @State private var showOnboarding = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Metrics.sectionSpacing) {
                brandHeader
                searchCard
                trendingSection
                recentSection
            }
            .padding(.horizontal, Metrics.screenPadding)
            // 悬浮标签栏会盖住底部内容：留出足够余量，让最后一条能完整露出。
            .padding(.bottom, 96)
        }
        .scrollDismissesKeyboard(.immediately)
        .background(theme.background.ignoresSafeArea())
        .navigationBarHidden(true)
        .onAppear {
            if !preferences.onboardingCompleted && !preferences.onboardingDismissedForever {
                showOnboarding = true
            }
        }
        .sheet(isPresented: $showOnboarding) {
            OnboardingView(onFinish: { dismissedForever in
                preferences.onboardingCompleted = true
                if dismissedForever {
                    preferences.onboardingDismissedForever = true
                }
                showOnboarding = false
            })
            .environment(\.theme, theme)
        }
    }

    // MARK: 品牌头

    private var brandHeader: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: "wave.3.right.circle.fill")
                .font(.system(size: 30, weight: .semibold))
                .foregroundStyle(theme.brand)
            VStack(alignment: .leading, spacing: 1) {
                Text("四野")
                    .font(.system(size: 24, weight: .heavy, design: .rounded))
                    .foregroundStyle(theme.textPrimary)
                Text("中文社交平台聚合搜索")
                    .font(.system(size: 12.5))
                    .foregroundStyle(theme.textSecondary)
            }
            Spacer()
            Button {
                searchFocused = true
            } label: {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(theme.textSecondary)
                    .frame(width: 40, height: 40)
                    .background(theme.surface, in: Circle())
                    .overlay(Circle().strokeBorder(theme.separator, lineWidth: 0.5))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("聚焦搜索框")
        }
        .padding(.top, 8)
    }

    // MARK: 搜索卡片

    private var searchCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            // 输入框
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(theme.textTertiary)
                TextField("搜点什么，比如「周末露营装备」", text: $query)
                    .accessibilityIdentifier("searchField")
                    .font(.system(size: 16))
                    .foregroundStyle(theme.textPrimary)
                    .focused($searchFocused)
                    .submitLabel(.search)
                    .onSubmit(submit)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                if !query.isEmpty {
                    Button {
                        query = ""
                        searchFocused = true
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 16))
                            .foregroundStyle(theme.textTertiary)
                            .frame(width: 30, height: 30)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("清空关键词")
                }
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 50)
            .background(theme.surfaceSecondary, in: RoundedRectangle(cornerRadius: 14, style: .continuous))

            // 平台范围
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("搜索范围")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(theme.textSecondary)
                    Spacer()
                    if preferences.selectedPlatforms.isEmpty {
                        Text("至少勾一个平台")
                            .font(.system(size: 11.5))
                            .foregroundStyle(theme.warning)
                    } else {
                        Text("已选 \(preferences.selectedPlatforms.count) 个")
                            .font(.system(size: 11.5))
                            .foregroundStyle(theme.textTertiary)
                    }
                }
                HStack(spacing: 8) {
                    ForEach(Platform.allCases) { platform in
                        platformToggle(platform)
                    }
                }
            }

            PrimaryButton(title: "开始搜索", systemImage: "magnifyingglass", isEnabled: !query.trimmingCharacters(in: .whitespaces).isEmpty) {
                submit()
            }
        }
        .padding(14)
        .background(theme.surface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(theme.separator.opacity(0.8), lineWidth: 0.5)
        )
        .shadow(color: .black.opacity(theme.isDark ? 0.25 : 0.05), radius: 18, y: 6)
    }

    private func platformToggle(_ platform: Platform) -> some View {
        let selected = preferences.selectedPlatforms.contains(platform)
        return Button {
            if selected {
                preferences.selectedPlatforms.removeAll { $0 == platform }
            } else {
                preferences.selectedPlatforms.append(platform)
                preferences.selectedPlatforms.sort { lhs, rhs in
                    (Platform.allCases.firstIndex(of: lhs) ?? 0) < (Platform.allCases.firstIndex(of: rhs) ?? 0)
                }
            }
        } label: {
            VStack(spacing: 5) {
                PlatformGlyph(platform: platform, size: 30)
                Text(platform.displayName)
                    .font(.system(size: 11.5, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? theme.textPrimary : theme.textTertiary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .background(
                selected ? theme.platformSoft(platform) : theme.surfaceSecondary.opacity(0.6),
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(selected ? theme.platformColor(platform).opacity(0.55) : .clear, lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(platform.displayName)\(selected ? "，已勾选" : "，未勾选")")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func submit() {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        searchFocused = false
        onSearch(trimmed)
    }

    // MARK: 热搜

    @ViewBuilder
    private var trendingSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                SectionHeader(title: "热搜", subtitle: "看看各平台在热什么")
                Spacer()
                Button {
                    Task { await model.refreshTrending() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(theme.textSecondary)
                        .frame(width: 36, height: 36)
                        .background(theme.surface, in: Circle())
                        .overlay(Circle().strokeBorder(theme.separator, lineWidth: 0.5))
                }
                .buttonStyle(.plain)
                .disabled(model.trendingLoading)
                .accessibilityLabel("刷新热搜")
            }

            if model.trendingLoading && model.trendingResults.isEmpty {
                Card {
                    LoadingRow(text: "正在取回各平台热词…")
                }
            } else {
                TrendingBoard(onPick: { word in
                    query = word
                    submit()
                })
            }
        }
    }

    // MARK: 最近搜索

    @ViewBuilder
    private var recentSection: some View {
        let history = model.librarySnapshot.searchHistory
        if !history.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    SectionHeader(title: "最近搜索")
                    Spacer()
                    Button("清空") {
                        try? model.library.clearSearchHistory()
                    }
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(theme.brand)
                    .buttonStyle(.plain)
                }
                VStack(spacing: 0) {
                    ForEach(Array(history.prefix(5).enumerated()), id: \.element.keyword) { index, entry in
                        Button {
                            query = entry.keyword
                            submit()
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "clock")
                                    .font(.system(size: 13))
                                    .foregroundStyle(theme.textTertiary)
                                Text(entry.keyword)
                                    .font(.system(size: 14.5))
                                    .foregroundStyle(theme.textPrimary)
                                    .lineLimit(1)
                                Spacer()
                                Image(systemName: "arrow.up.left")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(theme.textTertiary)
                            }
                            .padding(.horizontal, 14)
                            .frame(minHeight: 46)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        if index < min(history.count, 5) - 1 {
                            Divider().overlay(theme.separator).padding(.leading, 38)
                        }
                    }
                }
                .background(theme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(theme.separator.opacity(0.7), lineWidth: 0.5)
                )
            }
        }

        if !lastKeyword.isEmpty {
            Button(action: onReopenLast) {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.uturn.backward.circle")
                        .font(.system(size: 15, weight: .semibold))
                    Text("查看上次搜索「\(lastKeyword)」")
                        .font(.system(size: 14, weight: .medium))
                        .lineLimit(1)
                }
                .foregroundStyle(theme.brand)
                .padding(.horizontal, 14)
                .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
                .background(theme.brandSoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .buttonStyle(.plain)
        }
    }
}

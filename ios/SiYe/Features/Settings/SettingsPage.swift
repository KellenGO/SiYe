import SwiftUI
import SiYeCore

struct SettingsPage: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var preferences: AppPreferences
    @Environment(\.theme) private var theme
    @Environment(\.dynamicTypeSize) private var typeSize

    @State private var showGuide = false
    @State private var showLicense = false

    var body: some View {
        NavigationStack {
            Form {
                appearance
                searchOptions
                Section("阅读") {
                    Stepper(value: $preferences.readerFontSize, in: 16...24, step: 1) {
                        LabeledContent("正文字号", value: "\(Int(preferences.readerFontSize))")
                    }
                }
                .listRowBackground(theme.surface)
                Section {
                    Toggle("记录搜索词", isOn: $preferences.rememberSearches)
                        .accessibilityIdentifier("rememberSearches")
                    Toggle("记录浏览内容", isOn: $preferences.rememberVisits)
                        .accessibilityIdentifier("rememberVisits")
                } header: {
                    Text("本机记录")
                } footer: {
                    Text("关闭后停止新增，已有记录可在搜索首页和历史页清空。平台仍可能记录你的访问。")
                }
                .listRowBackground(theme.surface)
                Section("关于四野") {
                    Button("使用指南", systemImage: "book") { showGuide = true }
                    NavigationLink { AboutView() } label: { Label("功能与限制", systemImage: "info.circle") }
                    Button("项目许可证", systemImage: "doc.text") { showLicense = true }
                    LabeledContent("版本", value: "\(Bundle.main.appVersion)（\(Bundle.main.buildNumber)）")
                }
                .listRowBackground(theme.surface)
            }
            .scrollContentBackground(.hidden)
            .background(theme.background.ignoresSafeArea())
            .navigationTitle("设置")
            .sheet(isPresented: $showGuide) { OnboardingView() }
            .sheet(isPresented: $showLicense) { LicenseTextView() }
        }
    }

    private var appearance: some View {
        Section("外观") {
            let layout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(spacing: 6))
                : AnyLayout(HStackLayout(spacing: 6))
            layout {
                ForEach([ThemeMode.system, .light, .dark]) { mode in
                    let selected = preferences.themeMode == mode
                    Button {
                        preferences.themeMode = mode
                    } label: {
                        Text(mode.displayName)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(selected ? theme.onBrand : theme.textSecondary)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background(selected ? theme.brand : theme.surfaceSecondary, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier("themeMode\(mode.rawValue.capitalized)")
                }
            }
            .padding(.vertical, 4)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: typeSize.isAccessibilitySize ? 2 : 4), spacing: 16) {
                ForEach(AccentColorChoice.allCases) { accent in
                    let selected = preferences.accent == accent
                    Button {
                        preferences.accent = accent
                    } label: {
                        VStack(spacing: 6) {
                            Circle()
                                .fill(theme.isDark ? accent.dark : accent.light)
                                .frame(width: 30, height: 30)
                                .overlay {
                                    if selected {
                                        Image(systemName: "checkmark").font(.footnote.bold()).foregroundStyle(theme.onBrand)
                                    }
                                }
                            Text(accent.displayName)
                                .font(.footnote)
                                .foregroundStyle(selected ? theme.textPrimary : theme.textSecondary)
                        }
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("主题色 \(accent.displayName)")
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier("accent.\(accent.rawValue)")
                }
            }
            .padding(.vertical, 8)
        }
        .listRowBackground(theme.surface)
    }

    private var searchOptions: some View {
        Section {
            NavigationLink {
                List {
                    ForEach(Platform.allCases) { platform in
                        Toggle(isOn: selection(platform)) {
                            HStack {
                                PlatformGlyph(platform: platform)
                                Text(platform.displayName)
                            }
                        }
                    }
                }
                .navigationTitle("搜索平台")
                .navigationBarTitleDisplayMode(.inline)
            } label: {
                LabeledContent("搜索平台", value: "已选 \(preferences.selectedPlatforms.count) 个")
            }
            Picker("排序", selection: Binding(get: { preferences.sortMode }, set: { model.setSortMode($0) })) {
                ForEach(SearchSortMode.allCases, id: \.self) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }
            Toggle("网格显示结果", isOn: $preferences.usesGridLayout)
            Stepper(value: $preferences.limitPerPlatform, in: Platform.minLimitPerPlatform...Platform.maxLimitPerPlatform) {
                LabeledContent("每个平台", value: "\(preferences.limitPerPlatform) 条")
            }
        } header: {
            Text("搜索")
        } footer: {
            Text("每个平台默认每页 \(Platform.defaultLimitPerPlatform) 条。知乎每页最多 20 条，小红书和抖音仅显示网页首批结果。")
        }
        .listRowBackground(theme.surface)
    }

    private func selection(_ platform: Platform) -> Binding<Bool> {
        Binding {
            preferences.selectedPlatforms.contains(platform)
        } set: { enabled in
            preferences.selectedPlatforms = Platform.allCases.filter {
                $0 == platform ? enabled : preferences.selectedPlatforms.contains($0)
            }
        }
    }
}

private struct AboutView: View {
    var body: some View {
        List {
            Section("搜索") {
                Text("B站和知乎通过平台接口搜索。小红书和抖音读取内置网页已经显示的结果。平台要求登录或验证时，需由你在官方页面完成。")
                Text("热搜来自抖音、B站和知乎。热搜榜的选择与搜索平台相互独立。")
            }
            Section("浏览与评论") {
                Text("B站视频使用内嵌播放器，其他视频在四野内打开平台网页。播放权限由平台决定，内容受限时可查看原文。")
                Text("评论面板仅供查看。B站视频、知乎文章和回答支持分页。小红书和抖音仅显示网页已加载的评论。")
            }
            Section("本机资料") {
                Text("收藏与记录保存在这台设备上。可在收藏页导出 JSON 备份。备份不含登录凭据和历史记录，换机导入后可能需要重新登录。")
                Text("登录状态由系统网页组件管理。在账号页可以清除四野使用的网页登录数据，收藏和历史仍会保留。")
            }
            Section("使用范围") {
                Text("四野基于 MediaCrawler，仅供个人非商业学习。内容与商标归原权利人所有。使用时请遵守项目许可证和平台条款。")
            }
        }
        .navigationTitle("功能与限制")
        .navigationBarTitleDisplayMode(.inline)
    }
}

extension Bundle {
    var appVersion: String {
        (infoDictionary?["CFBundleShortVersionString"] as? String) ?? "1.0.0"
    }

    var buildNumber: String {
        (infoDictionary?["CFBundleVersion"] as? String) ?? "1"
    }
}

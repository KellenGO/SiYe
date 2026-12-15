import SwiftUI
import SiYeCore

struct HistoryPage: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var preferences: AppPreferences
    @Environment(\.theme) private var theme
    @Environment(\.openSearchTab) private var openSearchTab
    @State private var route = LibraryRoute()
    @State private var confirmClear = false
    @State private var platform: Platform?
    @State private var search = ""

    private var history: [HistoryEntry] { model.librarySnapshot.history }

    var body: some View {
        let filter = ResultFilter(platform: platform, text: search)
        let visible = history.filter { filter.matches($0.item) }
        NavigationStack {
            List {
                if let error = model.library.loadError {
                    InlineNotice(text: error.userMessage, kind: .error)
                        .listRowBackground(Color.clear)
                } else if !preferences.rememberVisits {
                    InlineNotice(text: "已暂停记录新的浏览内容。")
                        .listRowBackground(Color.clear)
                }
                if history.isEmpty && model.library.loadError == nil {
                    EmptyStateView(systemImage: "clock.arrow.circlepath", title: "还没有浏览记录",
                                   actionTitle: "去搜索", action: { openSearchTab() })
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                } else if visible.isEmpty && filter.isActive {
                    EmptyStateView(systemImage: "magnifyingglass", title: "没有匹配的记录",
                                   actionTitle: "清除筛选", action: { platform = nil; search = "" })
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
                ForEach(visible) { entry in
                    let item = entry.item
                    ItemCard(item: item, dateInfo: RelativeTime.text(from: entry.visitedAt),
                             onOpen: { route.open(item) }, onDetail: { route.detail = item })
                        .listRowSeparator(.hidden)
                        .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                        .listRowBackground(Color.clear)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button("删除记录", systemImage: "trash", role: .destructive) {
                                model.changeLibrary { try model.library.removeHistory(item) }
                            }
                        }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(theme.background.ignoresSafeArea())
            .navigationTitle("历史")
            .searchable(text: $search, prompt: "搜索浏览记录")
            .libraryDestinations($route)
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if !history.isEmpty {
                        Menu {
                            Picker("平台", selection: $platform) {
                                Text("全部平台").tag(Platform?.none)
                                ForEach(Platform.allCases) { source in
                                    Text(source.displayName).tag(Optional(source))
                                }
                            }
                        } label: {
                            if let platform { Text(platform.displayName) }
                            else { Image(systemName: "line.3.horizontal.decrease.circle") }
                        }
                        .accessibilityLabel("筛选浏览平台")
                        .accessibilityValue(platform?.displayName ?? "全部平台")
                        .accessibilityIdentifier("historyPlatform")
                        Button { confirmClear = true } label: { Image(systemName: "trash") }
                            .accessibilityLabel("清空浏览记录")
                            .accessibilityIdentifier("clearHistory")
                    }
                }
            }
            .confirmationDialog("清空全部 \(history.count) 条浏览记录？", isPresented: $confirmClear, titleVisibility: .visible) {
                Button("清空浏览记录", role: .destructive) {
                    if model.changeLibrary("已清空浏览记录", { try model.library.clearHistory() }) {
                        search = ""
                        platform = nil
                    }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("所有平台的本机浏览记录都会清除。收藏和搜索记录会保留。")
            }
        }
    }
}

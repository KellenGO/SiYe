// 四野 iOS —— 本地收藏页。
//
// 结构对齐桌面端：根页是收藏夹（全部收藏 + 自建夹 + 稍后再看入口），
// 进入某个收藏夹后看它的条目。一条内容可以属于多个自建收藏夹，底层只存一份。
// 取消收藏会保留独立的稍后再看状态。

import SwiftUI
import SiYeCore
import UniformTypeIdentifiers

struct FavoritesPage: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var preferences: AppPreferences
    @Environment(\.theme) private var theme
    @Environment(\.openAccounts) private var openAccounts

    @State private var activeFolder: FolderSelection?
    @State private var showNewFolder = false
    @State private var newFolderName = ""
    @State private var newFolderSummary = ""
    @State private var folderError: String?
    @State private var detailItem: SearchItem?
    @State private var readingItem: SearchItem?
    @State private var pendingRemove: SearchItem?
    @State private var showExport = false
    @State private var showImport = false
    @State private var exportDocument: BackupDocument?
    @State private var importError: String?
    @State private var importSummary: String?
    @State private var backupBusy = false

    enum FolderSelection: Hashable, Identifiable {
        case all
        case watchLater
        case custom(String)

        var id: String {
            switch self {
            case .all: "all"
            case .watchLater: "later"
            case .custom(let name): "custom:\(name)"
            }
        }
    }

    var body: some View {
        NavigationStack {
            Group {
                if let activeFolder {
                    FolderItemsView(selection: activeFolder, onBack: {
                        withAnimation(.easeInOut(duration: 0.2)) { self.activeFolder = nil }
                    }, onOpenDetail: { detailItem = $0 }, onOpenReading: { readingItem = $0 }, onRequestRemove: { pendingRemove = $0 })
                    .transition(.opacity)
                } else {
                    rootView
                        .transition(.opacity)
                }
            }
            .background(theme.background.ignoresSafeArea())
            .navigationBarHidden(true)
            .animation(.easeInOut(duration: 0.2), value: activeFolder)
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
            .confirmationDialog("取消收藏这条内容？", isPresented: Binding(get: { pendingRemove != nil }, set: { if !$0 { pendingRemove = nil } }), titleVisibility: .visible, presenting: pendingRemove) { item in
                Button("取消收藏", role: .destructive) {
                    model.removeFavorite(item)
                    pendingRemove = nil
                }
                Button("保留", role: .cancel) { pendingRemove = nil }
            } message: { item in
                Text(model.removalMessage(for: item))
            }
            .alert("新建收藏夹", isPresented: $showNewFolder) {
                TextField("名称（最多 24 字）", text: $newFolderName)
                TextField("简介（可选）", text: $newFolderSummary)
                Button("取消", role: .cancel) {
                    resetNewFolder()
                }
                Button("新建") {
                    createFolder()
                }
            } message: {
                if let folderError {
                    Text(folderError)
                } else {
                    Text("收藏夹用来归类收藏内容，一条内容可以放进多个收藏夹。")
                }
            }
        }
    }

    // MARK: 根页

    private var rootView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                quickStats
                folderGrid
                backupSection
                if Self.favorites(in: model.librarySnapshot, folder: nil).isEmpty {
                    Card {
                        VStack(spacing: 10) {
                            Image(systemName: "star")
                                .font(.system(size: 26, weight: .light))
                                .foregroundStyle(theme.textTertiary)
                            Text("还没有收藏")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(theme.textPrimary)
                            Text("在搜索结果或阅读页点「收藏」，内容会保存在这台设备上。")
                                .font(.system(size: 12.5))
                                .foregroundStyle(theme.textSecondary)
                                .multilineTextAlignment(.center)
                                .fixedSize(horizontal: false, vertical: true)
                            SecondaryButton(title: "去搜索", systemImage: "magnifyingglass") {
                                openSearch()
                            }
                            .padding(.top, 2)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                    }
                }
            }
            .padding(.horizontal, Metrics.screenPadding)
            .padding(.bottom, 96)
        }
        .onAppear {
            // 进入收藏页时刷新一次（数据已在内存，这里只是确保状态最新）。
        }
    }

    private var header: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 2) {
                Text("收藏")
                    .font(Typography.pageTitle)
                    .foregroundStyle(theme.textPrimary)
                Text("保存在这台设备 · 最多 \(LibraryStore.maxEntries) 条")
                    .font(.system(size: 12))
                    .foregroundStyle(theme.textTertiary)
            }
            Spacer()
            Button {
                resetNewFolder()
                showNewFolder = true
            } label: {
                Image(systemName: "folder.badge.plus")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(theme.brand)
                    .frame(width: 40, height: 40)
                    .background(theme.brandSoft, in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("新建收藏夹")
        }
        .padding(.top, 8)
    }

    private var quickStats: some View {
        let favorites = Self.favorites(in: model.librarySnapshot, folder: nil)
        let later = model.librarySnapshot.entries.filter(\.watchLater)
        return HStack(spacing: 10) {
            statCard(value: favorites.count, label: "已收藏", icon: "star.fill", tint: theme.brand)
            statCard(value: later.count, label: "稍后再看", icon: "clock.fill", tint: theme.warning)
            statCard(value: model.librarySnapshot.history.count, label: "看过", icon: "eye.fill", tint: theme.textSecondary)
        }
    }

    private func statCard(value: Int, label: String, icon: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 11))
                    .foregroundStyle(tint)
                Text(label)
                    .font(.system(size: 11.5))
                    .foregroundStyle(theme.textTertiary)
            }
            Text("\(value)")
                .font(.system(size: 22, weight: .heavy, design: .rounded))
                .foregroundStyle(theme.textPrimary)
                .monospacedDigit()
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(theme.separator.opacity(0.7), lineWidth: 0.5)
        )
    }

    private var folderGrid: some View {
        VStack(alignment: .leading, spacing: 10) {
            // 全部收藏
            Button {
                activeFolder = .all
            } label: {
                folderRow(
                    title: "全部收藏",
                    subtitle: "所有已收藏的内容",
                    count: Self.favorites(in: model.librarySnapshot, folder: nil).count,
                    icon: "tray.full.fill",
                    tint: theme.brand
                )
            }
            .buttonStyle(.plain)

            Button {
                activeFolder = .watchLater
            } label: {
                folderRow(
                    title: "稍后再看",
                    subtitle: "与收藏互相独立",
                    count: model.librarySnapshot.entries.filter(\.watchLater).count,
                    icon: "clock.fill",
                    tint: theme.warning
                )
            }
            .buttonStyle(.plain)

            let folders = model.librarySnapshot.folders
            if !folders.isEmpty {
                HStack {
                    Text("自建收藏夹")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(theme.textTertiary)
                    Spacer()
                }
                .padding(.top, 4)
                ForEach(folders) { folder in
                    Button {
                        activeFolder = .custom(folder.name)
                    } label: {
                        folderRow(
                            title: folder.name,
                            subtitle: folder.summary.isEmpty ? "自建收藏夹" : folder.summary,
                            count: Self.favorites(in: model.librarySnapshot, folder: folder.name).count,
                            icon: "folder.fill",
                            tint: theme.brand
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func folderRow(title: String, subtitle: String, count: Int, icon: String, tint: Color) -> some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(tint.opacity(theme.isDark ? 0.20 : 0.10))
                    .frame(width: 40, height: 40)
                Image(systemName: icon)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(tint)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 15.5, weight: .semibold))
                    .foregroundStyle(theme.textPrimary)
                    .lineLimit(1)
                Text(subtitle)
                    .font(.system(size: 12))
                    .foregroundStyle(theme.textTertiary)
                    .lineLimit(1)
            }
            Spacer()
            Text("\(count)")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(theme.textSecondary)
                .monospacedDigit()
            Image(systemName: "chevron.right")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(theme.textTertiary)
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 62)
        .background(theme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(theme.separator.opacity(0.7), lineWidth: 0.5)
        )
        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var backupSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "备份", subtitle: "可与桌面版互导，包含收藏、稍后再看和备注。")
            Card {
                VStack(spacing: 10) {
                    HStack(spacing: 10) {
                        SecondaryButton(title: "导出备份", systemImage: "square.and.arrow.up") {
                            prepareExport()
                        }
                        SecondaryButton(title: "导入备份", systemImage: "square.and.arrow.down") {
                            showImport = true
                        }
                    }
                    .disabled(backupBusy || model.library.loadError != nil)
                    if backupBusy { ProgressView("正在处理备份…") }
                    if let error = model.library.loadError {
                        Text(error.userMessage)
                            .font(.footnote)
                            .foregroundStyle(theme.danger)
                    }
                    if let importSummary {
                        Text(importSummary)
                            .font(.system(size: 12.5))
                            .foregroundStyle(theme.ok)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if let importError {
                        Text(importError)
                            .font(.system(size: 12.5))
                            .foregroundStyle(theme.danger)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
        .fileExporter(
            isPresented: $showExport,
            document: exportDocument,
            contentType: .json,
            defaultFilename: "siye-favorites-\(Self.dateStamp())"
        ) { result in
            switch result {
            case .success: model.toast = ToastMessage(text: "收藏备份已导出", kind: .success)
            case .failure: model.toast = ToastMessage(text: "导出未完成", kind: .warning)
            }
        }
        .fileImporter(isPresented: $showImport, allowedContentTypes: [.json]) { result in
            handleImport(result)
        }
    }

    // MARK: 操作

    private func openSearch() {
        // 通过通知让 MainTabs 切回搜索标签。
        NotificationCenter.default.post(name: .siyeSwitchToSearch, object: nil)
    }

    private func resetNewFolder() {
        newFolderName = ""
        newFolderSummary = ""
        folderError = nil
    }

    private func createFolder() {
        do {
            _ = try model.library.createFolder(name: newFolderName, summary: newFolderSummary)
            resetNewFolder()
        } catch let error as LibraryError {
            folderError = error.userMessage
            // 保持对话框打开：重新弹一次以显示错误。
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                showNewFolder = true
            }
        } catch {
            folderError = "新建失败"
        }
    }

    private func prepareExport() {
        backupBusy = true
        importSummary = nil
        importError = nil
        let library = model.library
        Task {
            defer { backupBusy = false }
            do {
                let data = try await Task.detached(priority: .userInitiated) {
                    try library.exportBackup()
                }.value
                exportDocument = BackupDocument(data: data)
                showExport = true
            } catch {
                importError = (error as? LibraryError)?.userMessage ?? "无法生成备份"
            }
        }
    }

    private func handleImport(_ result: Result<URL, Error>) {
        importSummary = nil
        importError = nil
        guard case .success(let url) = result else {
            if case .failure(let error) = result, (error as? CocoaError)?.code != .userCancelled {
                importError = "无法打开所选文件"
            }
            return
        }
        backupBusy = true
        let library = model.library
        Task {
            defer { backupBusy = false }
            do {
                let count = try await Task.detached(priority: .userInitiated) {
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    let file = try FileHandle(forReadingFrom: url)
                    defer { try? file.close() }
                    let data = try file.read(upToCount: LibraryStore.maxBackupBytes + 1) ?? Data()
                    return try library.importBackup(data)
                }.value
                importSummary = "合并完成，新增 \(count) 条，已保留本机备注。"
            } catch {
                importError = (error as? LibraryError)?.userMessage ?? "备份文件无法读取"
            }
        }
    }

    /// 已收藏条目（saved == true），可按自建收藏夹过滤，按收藏时间倒序。
    ///
    /// `LibraryStore` 上有同名方法，但这一页读的是 `@Published librarySnapshot`；
    /// 直接在快照上算，避免为了计数再走一次 store 的锁。
    static func favorites(in snapshot: LibrarySnapshot, folder: String?) -> [LibraryEntry] {
        snapshot.entries
            .filter { $0.saved && (folder == nil || $0.folders.contains(folder!)) }
            .sorted { $0.savedAt > $1.savedAt }
    }

    static func dateStamp() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd"
        return formatter.string(from: Date())
    }
}

/// 收藏夹内条目列表。
struct FolderItemsView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var preferences: AppPreferences
    @Environment(\.theme) private var theme

    let selection: FavoritesPage.FolderSelection
    let onBack: () -> Void
    let onOpenDetail: (SearchItem) -> Void
    let onOpenReading: (SearchItem) -> Void
    let onRequestRemove: (SearchItem) -> Void

    @State private var pendingDeleteFolder = false
    @State private var editingFolderName: String?
    @State private var editName = ""
    @State private var editSummary = ""

    private var title: String {
        switch selection {
        case .all: "全部收藏"
        case .watchLater: "稍后再看"
        case .custom(let name): name
        }
    }

    private var entries: [LibraryEntry] {
        switch selection {
        case .all:
            return model.librarySnapshot.entries.filter(\.saved).sorted { $0.savedAt > $1.savedAt }
        case .watchLater:
            return model.librarySnapshot.entries.filter(\.watchLater).sorted { $0.updatedAt > $1.updatedAt }
        case .custom(let name):
            return model.librarySnapshot.entries
                .filter { $0.saved && $0.folders.contains(name) }
                .sorted { $0.savedAt > $1.savedAt }
        }
    }

    private var summary: String? {
        if case .custom(let name) = selection {
            return model.librarySnapshot.folders.first { $0.name == name }?.summary
        }
        switch selection {
        case .watchLater: return "与收藏互相独立，只由「稍后再看」按钮控制"
        default: return nil
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Button(action: onBack) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(theme.textPrimary)
                        .frame(width: 36, height: 36)
                        .background(theme.surface, in: Circle())
                        .overlay(Circle().strokeBorder(theme.separator, lineWidth: 0.5))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("返回收藏夹")
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.system(size: 20, weight: .bold))
                        .foregroundStyle(theme.textPrimary)
                        .lineLimit(1)
                    if let summary, !summary.isEmpty {
                        Text(summary)
                            .font(.system(size: 11.5))
                            .foregroundStyle(theme.textTertiary)
                            .lineLimit(1)
                    }
                }
                Spacer()
                Text("\(entries.count) 条")
                    .font(.system(size: 12.5))
                    .foregroundStyle(theme.textTertiary)
                if case .custom(let name) = selection {
                    Menu {
                        Button {
                            editName = name
                            editSummary = model.librarySnapshot.folders.first { $0.name == name }?.summary ?? ""
                            editingFolderName = name
                        } label: {
                            Label("编辑名称与简介", systemImage: "pencil")
                        }
                        Button(role: .destructive) {
                            pendingDeleteFolder = true
                        } label: {
                            Label("删除收藏夹", systemImage: "trash")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .font(.system(size: 20))
                            .foregroundStyle(theme.textSecondary)
                            .frame(width: 36, height: 36)
                    }
                    .accessibilityLabel("收藏夹操作")
                }
            }
            .padding(.horizontal, Metrics.screenPadding)
            .padding(.vertical, 8)

            if entries.isEmpty {
                ScrollView {
                    EmptyStateView(
                        systemImage: selection == .watchLater ? "clock" : "star",
                        title: selection == .watchLater ? "稍后再看是空的" : "这个收藏夹还没有内容",
                        message: selection == .watchLater
                            ? "在结果卡片上点「稍后看」，内容会出现在这里。"
                            : "在搜索结果或详情里点「收藏」，再通过「编辑归属」放进这个收藏夹。"
                    )
                }
            } else {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(entries) { entry in
                            savedRow(entry)
                        }
                    }
                    .padding(.horizontal, Metrics.screenPadding)
                    .padding(.top, 6)
                    .padding(.bottom, 96)
                }
            }
        }
        .background(theme.background.ignoresSafeArea())
        .confirmationDialog("删除收藏夹「\(title)」？", isPresented: $pendingDeleteFolder, titleVisibility: .visible) {
            Button("删除收藏夹", role: .destructive) {
                try? model.library.deleteFolder(name: title)
                onBack()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("删除收藏夹不会删除里面的内容，只会解除它们与该收藏夹的归属。")
        }
        .alert("编辑收藏夹", isPresented: Binding(get: { editingFolderName != nil }, set: { if !$0 { editingFolderName = nil } })) {
            TextField("名称", text: $editName)
            TextField("简介", text: $editSummary)
            Button("取消", role: .cancel) { editingFolderName = nil }
            Button("保存") {
                if let old = editingFolderName {
                    do {
                        if editName != old { try model.library.renameFolder(from: old, to: editName) }
                        try model.library.updateFolder(name: editName, summary: editSummary)
                    } catch let error as LibraryError {
                        model.toast = ToastMessage(text: error.userMessage, kind: .error)
                    } catch {
                        model.toast = ToastMessage(text: "保存失败", kind: .error)
                    }
                }
                editingFolderName = nil
            }
        } message: {
            Text("名称最多 24 字，简介最多 120 字。")
        }
    }

    private func savedRow(_ entry: LibraryEntry) -> some View {
        let item = entry.item
        return VStack(alignment: .leading, spacing: 0) {
            Button {
                if item.supportsInAppReading {
                    onOpenReading(item)
                } else {
                    onOpenDetail(item)
                }
            } label: {
                HStack(alignment: .top, spacing: 12) {
                    RemoteCover(url: URLSafety.httpsURL(item.coverURL, allowedHosts: coverHosts(for: item)),
                                platform: item.platform,
                                aspectRatio: 16.0 / 10.0,
                                cornerRadius: 10)
                        .frame(width: 104)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(item.title)
                            .font(.system(size: 14.5, weight: .semibold))
                            .foregroundStyle(theme.textPrimary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                        HStack(spacing: 6) {
                            PlatformBadge(platform: item.platform, compact: true)
                            if let author = item.author, !author.isEmpty {
                                Text("·").foregroundStyle(theme.textTertiary)
                                Text(author)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(theme.textTertiary)
                                    .lineLimit(1)
                            }
                        }
                        if !entry.note.isEmpty {
                            HStack(alignment: .top, spacing: 4) {
                                Image(systemName: "note.text")
                                    .font(.system(size: 10))
                                    .foregroundStyle(theme.textTertiary)
                                Text(entry.note)
                                    .font(.system(size: 12))
                                    .foregroundStyle(theme.textSecondary)
                                    .lineLimit(2)
                            }
                            .padding(.top, 1)
                        }
                        if case .custom = selection, entry.folders.count > 1 {
                            Text(entry.folders.filter { $0 != title }.prefix(2).joined(separator: " · "))
                                .font(.system(size: 11))
                                .foregroundStyle(theme.brand)
                                .lineLimit(1)
                        }
                    }
                }
                .padding(12)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Divider().overlay(theme.separator.opacity(0.7))

            HStack(spacing: 0) {
                rowAction(title: item.supportsInAppReading ? "阅读" : "详情",
                          icon: item.supportsInAppReading ? "book" : "info.circle") {
                    if item.supportsInAppReading {
                        onOpenReading(item)
                    } else {
                        onOpenDetail(item)
                    }
                }
                .frame(maxWidth: .infinity)
                rowAction(title: "详情", icon: "info.circle") {
                    onOpenDetail(item)
                }
                .frame(maxWidth: .infinity)
                if selection == .watchLater {
                    rowAction(title: "移出稍后", icon: "clock.badge.xmark", tint: theme.warning) {
                        model.toggleWatchLater(item)
                    }
                    .frame(maxWidth: .infinity)
                } else {
                    rowAction(title: "取消收藏", icon: "star.slash", tint: theme.danger) {
                        onRequestRemove(item)
                    }
                    .frame(maxWidth: .infinity)
                }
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

    private func coverHosts(for item: SearchItem) -> [String] {
        switch item.platform {
        case .bilibili: ["hdslb.com", "bilibili.com"]
        case .zhihu: ["zhimg.com", "zhihu.com"]
        case .xhs: ["xhscdn.com"]
        case .douyin: DouyinWebParser.mediaHosts
        }
    }

    private func rowAction(title: String, icon: String, tint: Color? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 11.5, weight: .semibold))
                Text(title)
                    .font(.system(size: 12.5, weight: .medium))
            }
            .foregroundStyle(tint ?? theme.textSecondary)
            .frame(maxWidth: .infinity, minHeight: 40)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// 导出文档包装。
struct BackupDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    let data: Data

    init(data: Data) {
        self.data = data
    }

    init(configuration: ReadConfiguration) throws {
        data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

extension Notification.Name {
    static let siyeSwitchToSearch = Notification.Name("siye.switchToSearch")
}

import SwiftUI
import SiYeCore
import UniformTypeIdentifiers

private enum FolderSelection: Hashable, Identifiable {
    case all, later, custom(String)

    var id: String {
        switch self {
        case .all: "all"
        case .later: "later"
        case .custom(let name): "custom:\(name)"
        }
    }

    var title: String {
        switch self {
        case .all: "全部收藏"
        case .later: "稍后再看"
        case .custom(let name): name
        }
    }
}

struct FavoritesPage: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.theme) private var theme

    @State private var activeFolder: FolderSelection?
    @State private var showNewFolder = false
    @State private var search = ""
    @State private var route = LibraryRoute()
    @State private var showExport = false
    @State private var showImport = false
    @State private var exportDocument: BackupDocument?
    @State private var importError: String?
    @State private var importSummary: String?
    @State private var backupBusy = false

    private var entries: [LibraryEntry] { model.librarySnapshot.entries }
    private var folders: [LibraryFolder] { model.librarySnapshot.folders.sorted { $0.createdAt < $1.createdAt } }

    var body: some View {
        NavigationStack {
            Group {
                if search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    overview
                } else {
                    SavedItems(entries: entries.sorted { $0.updatedAt > $1.updatedAt }, search: search,
                               emptyTitle: "还没有收藏", route: $route)
                }
            }
            .background(theme.background.ignoresSafeArea())
            .searchable(text: $search, prompt: "标题、作者、备注或收藏夹")
            .navigationTitle("收藏")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showNewFolder = true } label: { Image(systemName: "folder.badge.plus") }
                        .accessibilityLabel("新建收藏夹")
                        .accessibilityIdentifier("newFolder")
                        .disabled(model.library.loadError != nil)
                }
            }
            .navigationDestination(item: $activeFolder) { selection in
                FolderItemsView(selection: selection)
            }
            .libraryDestinations($route)
            .sheet(isPresented: $showNewFolder) {
                FolderEditorSheet { name in
                    search = ""
                    activeFolder = .custom(name)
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

    private var overview: some View {
        let counts = model.library.folderCounts()
        return List {
            if let failure = model.library.loadError {
                Section { InlineNotice(text: failure.userMessage, kind: .error) }
            }
            Section {
                folderRow(.all, count: entries.filter(\.saved).count, icon: "star.fill", tint: theme.brand)
                folderRow(.later, count: entries.filter(\.watchLater).count, icon: "clock.fill", tint: theme.warning)
            }
            .listRowBackground(theme.surface)
            if !folders.isEmpty {
                Section("我的收藏夹") {
                    ForEach(folders) { folder in
                        folderRow(.custom(folder.name), count: counts[folder.name] ?? 0, icon: "folder.fill",
                                  tint: theme.brand, summary: folder.summary)
                    }
                }
                .listRowBackground(theme.surface)
            }
            Section {
                Button(action: prepareExport) { Label("导出备份", systemImage: "square.and.arrow.up") }
                    .disabled(backupBusy || model.library.loadError != nil || (entries.isEmpty && folders.isEmpty))
                    .accessibilityIdentifier("exportLibrary")
                Button { showImport = true } label: { Label("导入并合并", systemImage: "square.and.arrow.down") }
                    .disabled(backupBusy || model.library.loadError != nil)
                    .accessibilityIdentifier("importLibrary")
                if backupBusy { LoadingRow(text: "正在处理备份…") }
                if let importSummary { Text(importSummary).font(.footnote).foregroundStyle(theme.ok) }
                if let importError { Text(importError).font(.footnote).foregroundStyle(theme.danger) }
            } header: {
                Text("本机备份")
            } footer: {
                Text("JSON 文件含收藏、备注、收藏夹和稍后再看。导入会合并重复条目，保留本机已有的备注。")
            }
            .listRowBackground(theme.surface)
        }
        .scrollContentBackground(.hidden)
    }

    private func folderRow(_ folder: FolderSelection, count: Int, icon: String, tint: Color, summary: String = "") -> some View {
        Button {
            activeFolder = folder
        } label: {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .foregroundStyle(tint)
                    .frame(width: 38, height: 38)
                    .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 11))
                VStack(alignment: .leading, spacing: 4) {
                    Text(folder.title).font(.headline).foregroundStyle(theme.textPrimary)
                    if !summary.isEmpty { Text(summary).font(.footnote).foregroundStyle(theme.textSecondary).lineLimit(2) }
                }
                Spacer(minLength: 4)
                Text("\(count)").font(.subheadline).monospacedDigit().foregroundStyle(theme.textSecondary)
                Image(systemName: "chevron.forward").font(.caption.weight(.semibold)).foregroundStyle(theme.textTertiary)
            }
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("folder.\(folder.id)")
        .accessibilityLabel(folder.title)
        .accessibilityValue("\(count) 条")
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

    private static func dateStamp() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd"
        return formatter.string(from: Date())
    }
}

private struct FolderItemsView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss
    @State var selection: FolderSelection
    @State private var route = LibraryRoute()
    @State private var search = ""
    @State private var editFolder: LibraryFolder?
    @State private var deleting = false

    private var folder: LibraryFolder? {
        guard case .custom(let name) = selection else { return nil }
        return model.librarySnapshot.folders.first { $0.name == name }
    }

    private var entries: [LibraryEntry] {
        switch selection {
        case .all: model.library.favorites()
        case .later: model.library.watchLater()
        case .custom(let name): model.library.favorites(folder: name)
        }
    }

    var body: some View {
        SavedItems(entries: entries, search: search,
                   emptyTitle: selection == .later ? "稍后再看还是空的" : "这里还没有收藏",
                   route: $route)
            .background(theme.background.ignoresSafeArea())
            .navigationTitle(selection.title)
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $search, prompt: "搜索当前收藏夹")
            .libraryDestinations($route)
            .toolbar {
                if let folder {
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu {
                            Button("编辑收藏夹", systemImage: "pencil") { editFolder = folder }
                            Button("删除收藏夹", systemImage: "trash", role: .destructive) { deleting = true }
                        } label: { Image(systemName: "ellipsis") }
                        .accessibilityLabel("管理收藏夹")
                        .accessibilityIdentifier("manageFolder")
                    }
                }
            }
            .sheet(item: $editFolder) { value in
                FolderEditorSheet(folder: value) { name in selection = .custom(name) }
            }
            .confirmationDialog("删除「\(selection.title)」？", isPresented: $deleting, titleVisibility: .visible) {
                Button("删除收藏夹", role: .destructive) {
                    guard case .custom(let name) = selection else { return }
                    if model.changeLibrary("已删除收藏夹", { try model.library.deleteFolder(name: name) }) {
                        dismiss()
                    }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("夹内内容和备注仍会保留在全部收藏中。")
            }
    }
}

private struct SavedItems: View {
    @Environment(\.openSearchTab) private var openSearchTab
    let entries: [LibraryEntry]
    let search: String
    let emptyTitle: String
    @Binding var route: LibraryRoute

    var body: some View {
        let filter = ResultFilter(text: search)
        let matches = entries.filter { filter.matches($0.item, note: $0.note, folders: $0.folders) }
        ScrollView {
            LazyVStack(spacing: 12) {
                if matches.isEmpty {
                    if filter.isActive {
                        ContentUnavailableView.search(text: search)
                    } else {
                        EmptyStateView(systemImage: "bookmark", title: emptyTitle,
                                       actionTitle: "去搜索", action: { openSearchTab() })
                    }
                } else {
                    ForEach(matches) { entry in
                        ItemCard(item: entry.item, note: entry.note, onOpen: { route.open(entry.item) },
                                 onDetail: { route.detail = entry.item })
                    }
                }
            }
            .padding(16)
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.immediately)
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

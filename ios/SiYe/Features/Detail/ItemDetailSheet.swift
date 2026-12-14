// 四野 iOS —— 内容详情面板。
//
// 搜索结果、收藏、历史里点「详情 / 信息」都会打开它：展示已有字段（标题、
// 简介、作者、时间、指标、归属与备注），并提供「去站内阅读」「打开原文」
// 「收藏 / 稍后再看」操作。**不重新请求平台**——详情只展示已有快照。

import SwiftUI
import SiYeCore

struct ItemDetailSheet: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var preferences: AppPreferences
    @Environment(\.theme) private var theme
    @Environment(\.openAccounts) private var openAccounts
    @Environment(\.openURL) private var openURL
    @Environment(\.dismiss) private var dismiss

    let item: SearchItem
    var onOpenReading: (() -> Void)? = nil

    @State private var noteDraft = ""
    @State private var noteInitialized = false
    @State private var editingNote = false
    @State private var showFolderEditor = false
    @State private var pendingRemove = false

    private var entry: LibraryEntry? { model.library.entry(for: item) }
    private var isFavorite: Bool { model.library.isFavorite(item) }
    private var isLater: Bool { model.library.isWatchLater(item) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    hero
                    if !item.snippet.isEmpty {
                        section("简介") {
                            Text(item.snippet)
                                .font(.system(size: 14.5))
                                .foregroundStyle(theme.textPrimary)
                                .fixedSize(horizontal: false, vertical: true)
                                .lineSpacing(3)
                        }
                    }
                    metadataSection
                    if entry != nil {
                        noteSection
                        folderSection
                    }
                    actions
                    sourceLink
                }
                .padding(16)
                .padding(.bottom, 20)
            }
            .background(theme.background.ignoresSafeArea())
            .navigationTitle("内容详情")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") { dismiss() }
                        .foregroundStyle(theme.brand)
                }
            }
            .task {
                if !noteInitialized {
                    noteDraft = entry?.note ?? ""
                    noteInitialized = true
                }
            }
            .sheet(isPresented: $showFolderEditor) {
                FolderMembershipSheet(item: item)
                    .environmentObject(model)
                    .environment(\.theme, theme)
            }
            .confirmationDialog("取消收藏这条内容？", isPresented: $pendingRemove, titleVisibility: .visible) {
                Button("取消收藏", role: .destructive) {
                    model.removeFavorite(item)
                }
                Button("保留", role: .cancel) {}
            } message: {
                Text("取消收藏会把这条内容连同备注和收藏夹归属一起从本机移除。")
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }

    // MARK: 头部

    private var hero: some View {
        VStack(alignment: .leading, spacing: 10) {
            RemoteCover(url: URLSafety.httpsURL(item.coverURL, allowedHosts: coverHosts),
                        platform: item.platform,
                        aspectRatio: 16.0 / 9.0,
                        cornerRadius: 14)
            HStack(spacing: 8) {
                PlatformBadge(platform: item.platform)
                if item.contentType == .answer, let question = item.parentQuestionTitle, !question.isEmpty {
                    Text("·")
                        .foregroundStyle(theme.textTertiary)
                    Text(question)
                        .font(.system(size: 12))
                        .foregroundStyle(theme.textSecondary)
                        .lineLimit(1)
                }
                Spacer()
                if let duration = item.durationText {
                    Text(duration)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(theme.textSecondary)
                        .monospacedDigit()
                }
            }
            Text(item.title)
                .font(.system(size: 20, weight: .bold))
                .foregroundStyle(theme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            if let author = item.author, !author.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "person.crop.circle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(theme.textTertiary)
                    Text(author)
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(theme.textSecondary)
                }
            }
        }
    }

    private var coverHosts: [String] {
        switch item.platform {
        case .bilibili: ["hdslb.com", "bilibili.com"]
        case .zhihu: ["zhimg.com", "zhihu.com"]
        case .xhs: ["xhscdn.com"]
        case .douyin: DouyinWebParser.mediaHosts
        }
    }

    // MARK: 元数据

    private var metadataSection: some View {
        section("数据") {
            VStack(spacing: 0) {
                let metrics = metricRows
                if metrics.isEmpty {
                    Text("平台未提供可展示的互动数据。")
                        .font(.system(size: 13))
                        .foregroundStyle(theme.textTertiary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    ForEach(Array(metrics.enumerated()), id: \.element.key) { index, row in
                        HStack {
                            Image(systemName: row.symbol)
                                .font(.system(size: 12))
                                .foregroundStyle(theme.textTertiary)
                                .frame(width: 20)
                            Text(row.label)
                                .font(.system(size: 13.5))
                                .foregroundStyle(theme.textSecondary)
                            Spacer()
                            Text(row.value)
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(theme.textPrimary)
                                .monospacedDigit()
                        }
                        .padding(.vertical, 8)
                        if index < metrics.count - 1 {
                            Divider().overlay(theme.separator)
                        }
                    }
                }
                if let published = item.publishedText {
                    Divider().overlay(theme.separator)
                    HStack {
                        Image(systemName: "calendar")
                            .font(.system(size: 12))
                            .foregroundStyle(theme.textTertiary)
                            .frame(width: 20)
                        Text("发布时间")
                            .font(.system(size: 13.5))
                            .foregroundStyle(theme.textSecondary)
                        Spacer()
                        Text(published)
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(theme.textPrimary)
                    }
                    .padding(.vertical, 8)
                }
            }
        }
    }

    private var metricRows: [(key: String, label: String, value: String, symbol: String)] {
        MetricKey.allCases.compactMap { key in
            guard let value = item.metrics[key.rawValue], value > 0 else { return nil }
            return (key.rawValue, key.displayName, MetricFormatter.compact(value), key.symbolName)
        }
    }

    // MARK: 备注与归属

    private var noteSection: some View {
        section("备注") {
            VStack(alignment: .leading, spacing: 8) {
                if editingNote {
                    TextEditor(text: $noteDraft)
                        .font(.system(size: 14))
                        .foregroundStyle(theme.textPrimary)
                        .scrollContentBackground(.hidden)
                        .padding(8)
                        .frame(minHeight: 96)
                        .background(theme.surfaceSecondary, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(theme.border, lineWidth: 1)
                        )
                    HStack {
                        Text("\(noteDraft.count)/\(LibraryStore.maxNoteLength)")
                            .font(.system(size: 11.5))
                            .foregroundStyle(noteDraft.count > LibraryStore.maxNoteLength ? theme.danger : theme.textTertiary)
                        Spacer()
                        Button("取消") {
                            noteDraft = entry?.note ?? ""
                            editingNote = false
                        }
                        .font(.system(size: 13.5))
                        .foregroundStyle(theme.textSecondary)
                        .buttonStyle(.plain)
                        Button("保存") {
                            model.updateNote(item, note: noteDraft)
                            editingNote = false
                        }
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(theme.brand)
                        .buttonStyle(.plain)
                        .disabled(noteDraft.count > LibraryStore.maxNoteLength)
                    }
                } else {
                    HStack(alignment: .top) {
                        Text(entry?.note.isEmpty == false ? (entry?.note ?? "") : "还没有备注")
                            .font(.system(size: 14))
                            .foregroundStyle(entry?.note.isEmpty == false ? theme.textPrimary : theme.textTertiary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button {
                            noteDraft = entry?.note ?? ""
                            editingNote = true
                        } label: {
                            Text("编辑")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(theme.brand)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private var folderSection: some View {
        section("所在收藏夹") {
            let folders = entry?.folders ?? []
            VStack(alignment: .leading, spacing: 8) {
                if isFavorite {
                    if folders.isEmpty {
                        Text("仅保存在「全部收藏」中")
                            .font(.system(size: 13.5))
                            .foregroundStyle(theme.textTertiary)
                    } else {
                        FlowLayout(spacing: 6) {
                            ForEach(folders, id: \.self) { name in
                                Text(name)
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundStyle(theme.brand)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(theme.brandSoft, in: Capsule(style: .continuous))
                            }
                        }
                    }
                    Button {
                        showFolderEditor = true
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "folder.badge.gearshape")
                            Text("编辑归属")
                        }
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(theme.brand)
                    }
                    .buttonStyle(.plain)
                } else {
                    Text("收藏后可选择要放进哪些自建收藏夹。")
                        .font(.system(size: 13))
                        .foregroundStyle(theme.textTertiary)
                }
            }
        }
    }

    // MARK: 操作

    private var actions: some View {
        VStack(spacing: 10) {
            if item.contentType.supportsInAppReading, let onOpenReading {
                PrimaryButton(title: "站内阅读", systemImage: "book") {
                    onOpenReading()
                }
            }
            HStack(spacing: 10) {
                SecondaryButton(
                    title: isFavorite ? "已收藏" : "收藏",
                    systemImage: isFavorite ? "star.fill" : "star",
                    tint: isFavorite ? theme.brand : nil
                ) {
                    if isFavorite {
                        pendingRemove = true
                    } else {
                        model.toggleFavorite(item)
                    }
                }
                SecondaryButton(
                    title: isLater ? "已稍后看" : "稍后再看",
                    systemImage: isLater ? "clock.fill" : "clock",
                    tint: isLater ? theme.brand : nil
                ) {
                    model.toggleWatchLater(item)
                }
            }
        }
    }

    private var sourceLink: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("平台未返回或无法读取的内容，可前往官方页面查看。")
                .font(.system(size: 12.5))
                .foregroundStyle(theme.textTertiary)
            Button {
                if let url = URLSafety.contentURL(item.url, platform: item.platform) {
                    openURL(url)
                } else {
                    model.toast = ToastMessage(text: "这条内容的原文地址无效", kind: .warning)
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "safari")
                    Text("在 \(item.platform.displayName) 打开原文")
                    Image(systemName: "arrow.up.right")
                        .font(.system(size: 10, weight: .bold))
                }
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(theme.brand)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(theme.brandSoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .buttonStyle(.plain)
        }
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(theme.textTertiary)
            VStack(alignment: .leading, spacing: 0) {
                content()
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(theme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(theme.separator.opacity(0.7), lineWidth: 0.5)
            )
        }
    }
}

/// 收藏夹归属编辑面板。
struct FolderMembershipSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss
    let item: SearchItem

    @State private var selected: Set<String> = []
    @State private var newFolderName = ""
    @State private var errorText: String?

    private var entry: LibraryEntry? { model.library.entry(for: item) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("选择要放进哪些自建收藏夹。「全部收藏」始终保留，无需选择。")
                        .font(.system(size: 13))
                        .foregroundStyle(theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)

                    let folders = model.librarySnapshot.folders
                    if folders.isEmpty {
                        Text("还没有自建收藏夹，可以在下方新建一个。")
                            .font(.system(size: 13.5))
                            .foregroundStyle(theme.textTertiary)
                    } else {
                        VStack(spacing: 0) {
                            ForEach(Array(folders.enumerated()), id: \.element.name) { index, folder in
                                Button {
                                    if selected.contains(folder.name) {
                                        selected.remove(folder.name)
                                    } else {
                                        selected.insert(folder.name)
                                    }
                                } label: {
                                    HStack(spacing: 10) {
                                        Image(systemName: selected.contains(folder.name) ? "checkmark.circle.fill" : "circle")
                                            .font(.system(size: 18))
                                            .foregroundStyle(selected.contains(folder.name) ? theme.brand : theme.textTertiary)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(folder.name)
                                                .font(.system(size: 15, weight: .medium))
                                                .foregroundStyle(theme.textPrimary)
                                            if !folder.summary.isEmpty {
                                                Text(folder.summary)
                                                    .font(.system(size: 12))
                                                    .foregroundStyle(theme.textTertiary)
                                                    .lineLimit(1)
                                            }
                                        }
                                        Spacer()
                                    }
                                    .padding(.horizontal, 12)
                                    .frame(minHeight: 48)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                if index < folders.count - 1 {
                                    Divider().overlay(theme.separator)
                                }
                            }
                        }
                        .background(theme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .strokeBorder(theme.separator, lineWidth: 0.5)
                        )
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Text("新建收藏夹")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(theme.textTertiary)
                        HStack(spacing: 8) {
                            TextField("收藏夹名称", text: $newFolderName)
                                .font(.system(size: 14.5))
                                .padding(.horizontal, 12)
                                .frame(height: 42)
                                .background(theme.surfaceSecondary, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .autocorrectionDisabled()
                            Button("新建") {
                                createFolder()
                            }
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(theme.brand)
                            .frame(minWidth: 52, minHeight: 42)
                            .buttonStyle(.plain)
                            .disabled(newFolderName.trimmingCharacters(in: .whitespaces).isEmpty)
                        }
                        if let errorText {
                            Text(errorText)
                                .font(.system(size: 12))
                                .foregroundStyle(theme.danger)
                        }
                    }
                }
                .padding(16)
            }
            .background(theme.background.ignoresSafeArea())
            .navigationTitle("编辑归属")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { dismiss() }
                        .foregroundStyle(theme.textSecondary)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") {
                        try? model.library.setFolders(item, folders: Array(selected))
                        dismiss()
                    }
                    .fontWeight(.semibold)
                    .foregroundStyle(theme.brand)
                }
            }
            .task {
                selected = Set(entry?.folders ?? [])
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func createFolder() {
        do {
            let folder = try model.library.createFolder(name: newFolderName)
            selected.insert(folder.name)
            newFolderName = ""
            errorText = nil
        } catch let error as LibraryError {
            errorText = error.userMessage
        } catch {
            errorText = "新建收藏夹失败"
        }
    }
}

/// 简易流式布局（用于收藏夹标签）。
struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var width: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > maxWidth {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            x += size.width + spacing
            width = max(width, x - spacing)
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: min(width, maxWidth), height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let maxWidth = bounds.width
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > maxWidth {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: bounds.minX + x, y: bounds.minY + y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

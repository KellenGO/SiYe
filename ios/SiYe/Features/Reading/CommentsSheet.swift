import SwiftUI
import SiYeCore

struct CommentsSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss
    let item: SearchItem
    @State private var comments: [ContentComment] = []
    @State private var next: CommentCursor?
    @State private var visited: Set<CommentCursor> = []
    @State private var visibleOnly = false
    @State private var error: PlatformError?
    @State private var loading = true
    @State private var attempt = 0
    @State private var showOriginal = false

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    ForEach(comments) { entry in
                        thread(entry)
                        Divider()
                    }
                    if loading {
                        LoadingRow(text: "正在加载评论…")
                    } else if let error {
                        VStack(spacing: 10) {
                            Text(error.message).foregroundStyle(theme.textSecondary).multilineTextAlignment(.center)
                            HStack(spacing: 14) {
                                Button("重试") { attempt += 1 }
                                    .accessibilityIdentifier("retryComments")
                                if item.originalPage != nil {
                                    Button("在原文查看") { showOriginal = true }
                                }
                            }
                            .frame(minHeight: 44)
                        }
                        .frame(maxWidth: .infinity, minHeight: 150)
                    } else if let next, !visited.contains(next) {
                        Button("加载更多评论") { attempt += 1 }
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .accessibilityIdentifier("moreComments")
                    } else if comments.isEmpty {
                        EmptyStateView(systemImage: "bubble.left", title: "暂无评论")
                    } else if visibleOnly {
                        Text("仅显示网页已加载的评论")
                            .font(.footnote)
                            .foregroundStyle(theme.textSecondary)
                            .frame(maxWidth: .infinity)
                    }
                }
                .padding(18)
                .frame(maxWidth: 700)
                .frame(maxWidth: .infinity)
            }
            .background(theme.surface)
            .navigationTitle("评论")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }.accessibilityIdentifier("closeComments")
                }
                if item.originalPage != nil {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("打开原文", systemImage: "safari") { showOriginal = true }
                            .labelStyle(.iconOnly)
                    }
                }
            }
            .sheet(isPresented: $showOriginal) { OfficialPageSheet(platform: item.platform, url: item.originalPage) }
            .task(id: attempt) { await load() }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func thread(_ entry: ContentComment) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text(String(entry.author.prefix(1)))
                .font(.subheadline.weight(.semibold))
                .frame(width: 34, height: 34)
                .foregroundStyle(theme.brand)
                .background(theme.brandSoft, in: Circle())
                .overlay { if entry.author.isEmpty { Image(systemName: "person").foregroundStyle(theme.brand) } }
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 9) {
                comment(entry)
                if !entry.replies.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(entry.replies) { child in comment(child) }
                    }
                    .font(.subheadline)
                    .padding(12)
                    .background(theme.surfaceSecondary, in: RoundedRectangle(cornerRadius: 12))
                }
            }
        }
    }

    private func comment(_ row: ContentComment) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text(row.author.isEmpty ? "用户" : row.author)
                    .fontWeight(.medium)
                    .lineLimit(2)
                Spacer(minLength: 0)
                if let likes = row.likes, likes > 0 {
                    Label(MetricFormatter.compact(likes), systemImage: "hand.thumbsup")
                        .accessibilityLabel("\(likes) 个赞")
                }
            }
            .font(.footnote)
            .foregroundStyle(theme.textSecondary)
            Text(row.text)
                .foregroundStyle(theme.textPrimary)
                .lineSpacing(4)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
    }

    private func load() async {
        error = nil
        loading = true
        defer { loading = false }
        do {
            let cursor = next
            let page = try await model.reading.comments(for: item, cursor: cursor)
            try Task.checkCancellation()
            if let cursor { visited.insert(cursor) }
            var ids = Set(comments.map(\.id))
            let incoming = page.comments.filter { ids.insert($0.id).inserted }
            comments.append(contentsOf: incoming)
            next = incoming.isEmpty ? nil : page.next
            visibleOnly = page.visibleOnly
        } catch {
            guard !Task.isCancelled else { return }
            self.error = error as? PlatformError ?? PlatformError(.network)
        }
    }
}

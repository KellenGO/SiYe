import SwiftUI
import SiYeCore

struct ItemDetailSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss
    let item: SearchItem
    var onOpenReading: (() -> Void)? = nil
    @State private var editor: LibraryEntry?
    @State private var showOriginal = false
    @State private var didRecordVisit = false

    private var metrics: [MetricKey] {
        MetricKey.allCases.filter { (item.metrics[$0.rawValue] ?? -1) >= 0 }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if let cover = item.displayCover {
                        RemoteCover(url: cover, platform: item.platform, aspectRatio: 16.0 / 9, cornerRadius: 18)
                            .overlay(alignment: .bottomTrailing) {
                                if let duration = item.durationText {
                                    Text(duration)
                                        .font(.footnote.weight(.semibold).monospacedDigit())
                                        .foregroundStyle(.white)
                                        .padding(.vertical, 3)
                                        .padding(.horizontal, 7)
                                        .background(.black.opacity(0.68), in: Capsule())
                                        .padding(12)
                                }
                            }
                    }
                    title
                    if !item.snippet.isEmpty && item.snippet != item.title {
                        Text(item.snippet)
                            .font(.body)
                            .lineSpacing(6)
                            .foregroundStyle(theme.textSecondary)
                            .textSelection(.enabled)
                    }
                    if let entry = model.library.entry(for: item) { savedDetails(entry) }
                    if !metrics.isEmpty { engagement }
                }
                .padding(20)
                .frame(maxWidth: 660)
                .frame(maxWidth: .infinity)
            }
            .background(theme.background)
            .navigationTitle("内容详情")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }.accessibilityIdentifier("closeDetail")
                }
                ToolbarItem(placement: .topBarTrailing) { ItemShareButton(item: item) }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) { actions }
            .sheet(item: $editor) { entry in FavoriteEditorSheet(entry: entry) }
            .sheet(isPresented: $showOriginal) {
                OfficialPageSheet(platform: item.platform, url: item.originalPage)
            }
            .onAppear {
                if !didRecordVisit && !item.supportsInAppReading {
                    didRecordVisit = true
                    model.recordVisit(item)
                }
            }
        }
        .presentationDragIndicator(.visible)
    }

    private var title: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                PlatformBadge(platform: item.platform)
                Text(item.contentType.displayName)
                if item.displayCover == nil, let duration = item.durationText {
                    Text(duration).monospacedDigit().accessibilityLabel("时长 \(duration)")
                }
                Spacer()
                if let date = item.publishedText { Text(date) }
            }
            .font(.footnote)
            .foregroundStyle(theme.textSecondary)
            Text(item.title)
                .font(.title2.weight(.bold))
                .foregroundStyle(theme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            if let author = item.author, !author.isEmpty {
                Label(author, systemImage: "person.circle")
                    .font(.subheadline)
                    .foregroundStyle(theme.textSecondary)
            }
        }
    }

    private var engagement: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 84), spacing: 10)], alignment: .leading, spacing: 16) {
            ForEach(metrics, id: \.self) { key in
                if let amount = item.metrics[key.rawValue] {
                    VStack(alignment: .leading, spacing: 6) {
                        Label(key.displayName, systemImage: key.symbolName)
                            .font(.footnote)
                            .foregroundStyle(theme.textSecondary)
                        Text(amount, format: .number)
                            .font(.headline.monospacedDigit())
                            .foregroundStyle(theme.textPrimary)
                            .minimumScaleFactor(0.7)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    private func savedDetails(_ entry: LibraryEntry) -> some View {
        Button { editor = entry } label: {
            Card {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Label(entry.saved ? "编辑收藏" : "编辑备注", systemImage: "square.and.pencil")
                            .font(.headline).foregroundStyle(theme.brand)
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(theme.textTertiary)
                    }
                    if !entry.note.isEmpty {
                        Text(entry.note).font(.body).foregroundStyle(theme.textPrimary)
                    }
                    if !entry.folders.isEmpty {
                        Label(entry.folders.joined(separator: "、"), systemImage: "folder")
                            .font(.subheadline).foregroundStyle(theme.textSecondary)
                    }
                }
                .multilineTextAlignment(.leading)
            }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("editFavorite.\(item.id)")
    }

    private var actions: some View {
        VStack(spacing: 8) {
            if let toast = model.toast, toast.kind == .error {
                Text(toast.text).font(.footnote).foregroundStyle(theme.danger)
            }
            HStack(spacing: 12) {
                SaveButtons(item: item)
                Spacer()
                if item.supportsInAppReading, let onOpenReading {
                    Button {
                        showOriginal = true
                    } label: {
                        Image(systemName: "safari").frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("查看官方页面")
                    .disabled(item.originalPage == nil)
                    PrimaryButton(title: "阅读", systemImage: "book", action: onOpenReading)
                } else {
                    PrimaryButton(title: item.contentType == .video ? "打开视频" : "查看原文",
                                  systemImage: item.contentType == .video ? "play.fill" : "safari",
                                  isEnabled: item.originalPage != nil) {
                        showOriginal = true
                    }
                    .accessibilityIdentifier("openOfficialPage")
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .frame(maxWidth: 700)
        .frame(maxWidth: .infinity)
        .background(.regularMaterial)
    }
}

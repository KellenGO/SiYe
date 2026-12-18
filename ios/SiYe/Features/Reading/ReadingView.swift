import SwiftUI
import SiYeCore

struct ReadingView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var preferences: AppPreferences
    @Environment(\.theme) private var theme
    @Environment(\.openAccounts) private var openAccounts
    @ScaledMetric(relativeTo: .body) private var textScale: CGFloat = 1

    let target: ReadingTarget
    @State private var detail: ReadingDetail?
    @State private var rows: [ReadingRow] = []
    @State private var photos: [URL] = []
    @State private var failure: PlatformError?
    @State private var attempt = 0
    @State private var recorded = false
    @State private var showFontControls = false
    @State private var showOriginal = false
    @State private var showComments = false
    @State private var showDetails = false
    @State private var focusedImage: ReadingImage?

    private var item: SearchItem { detail?.item ?? target.item }
    private var fontSize: CGFloat { CGFloat(preferences.readerFontSize) * textScale }

    var body: some View {
        Group { content }
        .background(theme.surface.ignoresSafeArea())
        .navigationTitle(item.contentType.supportsInAppReading ? "阅读" : item.contentType.displayName)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if item.contentType.supportsInAppReading {
                    Button { showFontControls.toggle() } label: {
                        Image(systemName: "textformat.size")
                    }
                    .accessibilityLabel("调整字号")
                    .accessibilityIdentifier("readerFont")
                }
                Button { showDetails = true } label: {
                    Image(systemName: "ellipsis")
                }
                .accessibilityLabel("查看详情")
                .accessibilityIdentifier("readerDetails")
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if showFontControls, item.contentType.supportsInAppReading { fontBar }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { actions }
        .sheet(isPresented: $showComments) { CommentsSheet(item: item) }
        .sheet(isPresented: $showDetails) { ItemDetailSheet(item: item) }
        .sheet(isPresented: $showOriginal) {
            OfficialPageSheet(platform: item.platform, url: item.originalPage)
        }
        .fullScreenCover(item: $focusedImage) { photo in ReadingImageViewer(photo: photo) }
        .task(id: attempt) { await load() }
        #if DEBUG || SIYE_FEEDBACK
        .onChange(of: feedbackLocation, initial: true) {
            model.feedbackReader = (target.id, feedbackLocation)
            FeedbackLog.record("reader " + feedbackLocation)
        }
        .onDisappear {
            if model.feedbackReader?.id == target.id, focusedImage == nil { model.feedbackReader = nil }
        }
        #endif
    }

    #if DEBUG || SIYE_FEEDBACK
    private var feedbackLocation: String {
        let panel: FeedbackLog.ReaderPanel? = if showComments { .comments }
            else if showDetails { .details }
            else if showOriginal { .original }
            else if focusedImage != nil { .image }
            else { nil }
        return FeedbackLog.readingPage(item, panel: panel)
    }
    #endif

    @ViewBuilder
    private var content: some View {
        if let player = item.inlinePlayerURL {
            VideoPreview(item: item, player: player, showOriginal: { showOriginal = true },
                         showComments: { showComments = true })
        } else if item.contentType.supportsInAppReading {
            article
        } else {
            MediaPreview(item: item, url: item.originalPage, showOriginal: { showOriginal = true })
        }
    }

    private var article: some View {
        ScrollView {
            if !photos.isEmpty {
                NoteGallery(platform: item.platform, photos: photos, showOriginal: { showOriginal = true })
                    .frame(maxWidth: 620)
            }
            LazyVStack(alignment: .leading, spacing: 18) {
                header
                if let failure {
                    if let url = item.displayCover { imageBlock(url.absoluteString, caption: nil) }
                    unavailable(failure)
                } else if let detail {
                    if let notice = detail.notice, !notice.isEmpty, !detail.blocks.contains(.notice(notice)) {
                        InlineNotice(text: notice, kind: detail.limited ? .warning : .info)
                    } else if detail.limited, detail.notice == nil {
                        InlineNotice(text: "平台仅提供了部分正文。", kind: .warning)
                    }
                    ForEach(rows) { row in
                        blockView(row)
                    }
                } else {
                    LoadingRow(text: "正在读取正文…")
                }
            }
            .padding(.horizontal, 21)
            .padding(.vertical, 20)
            .frame(maxWidth: 710)
            .frame(maxWidth: .infinity)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                PlatformBadge(platform: item.platform)
                Text(item.contentType.displayName)
                Spacer()
                if let published = item.publishedText { Text(published) }
            }
            .font(.footnote)
            .foregroundStyle(theme.textSecondary)
            if let question = item.parentQuestionTitle, !question.isEmpty, question != item.title {
                Text(question)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(theme.brand)
                    .textSelection(.enabled)
            }
            Text(item.title)
                .font(.title.bold())
                .lineSpacing(3)
                .foregroundStyle(theme.textPrimary)
                .textSelection(.enabled)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("readerTitle")
            if let author = item.author, !author.isEmpty {
                HStack(spacing: 10) {
                    if let url = item.platform.imageURL(detail?.authorAvatarURL) {
                        ItemPhoto(url: url, platform: item.platform, size: .avatar) { phase in
                            if let image = phase.image { image.resizable().scaledToFill() }
                            else { theme.brandSoft }
                        }
                        .frame(width: 36, height: 36)
                        .clipShape(Circle())
                        .accessibilityHidden(true)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(author).font(.subheadline.weight(.semibold)).foregroundStyle(theme.textPrimary)
                        if let description = detail?.authorDescription, !description.isEmpty {
                            Text(description).font(.footnote).foregroundStyle(theme.textSecondary).lineLimit(3)
                        }
                    }
                }
            }
            Divider()
        }
    }

    private var actions: some View {
        HStack(spacing: 2) {
            SaveButtons(item: item)
            ItemShareButton(item: item)
            Spacer(minLength: 2)
            Button { showComments = true } label: {
                HStack(spacing: 5) {
                    Image(systemName: "bubble.left")
                    if let count = item.metrics[MetricKey.commentCount.rawValue], count > 0 {
                        Text(MetricFormatter.compact(count)).monospacedDigit()
                    } else {
                        Text("评论")
                    }
                }
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
                .frame(minWidth: 44, minHeight: 44)
            }
            .accessibilityLabel("查看评论")
            .accessibilityIdentifier("readerComments")
            Button { showOriginal = true } label: {
                Image(systemName: "safari").frame(width: 44, height: 44)
            }
            .accessibilityLabel("在四野内打开原文")
            .disabled(item.originalPage == nil)
            .accessibilityIdentifier("readerOriginal")
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 6)
        .frame(maxWidth: 710)
        .frame(maxWidth: .infinity)
        .background(.regularMaterial)
    }

    private var fontBar: some View {
        HStack(spacing: 16) {
            Stepper(value: $preferences.readerFontSize, in: 16...24, step: 1) {
                Text("正文字号  \(Int(preferences.readerFontSize))").monospacedDigit()
            }
            .accessibilityIdentifier("readerStepper")
            Button("完成") { showFontControls = false }.frame(minHeight: 44)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 6)
        .frame(maxWidth: 710)
        .frame(maxWidth: .infinity)
        .background(.regularMaterial)
    }

    @ViewBuilder
    private func blockView(_ row: ReadingRow) -> some View {
        switch row.block {
        case .paragraph(let text):
            prose(text)
        case .heading(let level, let text):
            Text(text)
                .font(.system(size: fontSize + (level <= 2 ? 5 : 2), weight: .bold))
                .foregroundStyle(theme.textPrimary)
                .padding(.top, 8)
                .textSelection(.enabled)
                .accessibilityAddTraits(.isHeader)
        case .quote(let text):
            prose(text)
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(theme.brandSoft, in: RoundedRectangle(cornerRadius: 12))
                .overlay(alignment: .leading) {
                    Capsule().fill(theme.brand).frame(width: 3).padding(.vertical, 10)
                }
        case .code(let text):
            ScrollView(.horizontal) {
                Text(text)
                    .font(.system(size: fontSize * 0.85, design: .monospaced))
                    .foregroundStyle(theme.textPrimary)
                    .fixedSize(horizontal: true, vertical: false)
                    .textSelection(.enabled)
                    .padding(14)
            }
            .background(theme.surfaceSecondary, in: RoundedRectangle(cornerRadius: 12))
        case .listItem(_, let text):
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(row.marker)
                    .font(.system(size: fontSize, weight: .medium))
                    .foregroundStyle(theme.brand)
                    .fixedSize()
                prose(text)
            }
        case .image(let raw, let caption):
            imageBlock(raw, caption: caption)
        case .notice(let text):
            InlineNotice(text: text)
        }
    }

    private func prose(_ text: String) -> some View {
        Text(text)
            .font(.system(size: fontSize))
            .lineSpacing(fontSize * 0.4)
            .foregroundStyle(theme.textPrimary)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
    }

    private func imageBlock(_ raw: String, caption: String?) -> some View {
        VStack(spacing: 8) {
            if let url = URLSafety.httpsURL(raw, allowedHosts: item.platform.imageHosts) {
                ItemPhoto(url: url, platform: item.platform, size: .article) { phase in
                    switch phase {
                    case .success(let image):
                        Button { focusedImage = ReadingImage(image: image, caption: caption) } label: {
                            image.resizable().scaledToFit()
                                .frame(maxWidth: .infinity)
                                .clipShape(RoundedRectangle(cornerRadius: 12))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(caption ?? "查看大图")
                        .accessibilityIdentifier("readingImage")
                    case .failure: imageFailure
                    default:
                        ProgressView().frame(maxWidth: .infinity, minHeight: 120)
                    }
                }
            } else {
                imageFailure
            }
            if let caption, !caption.isEmpty {
                Text(caption).font(.footnote).foregroundStyle(theme.textSecondary)
            }
        }
    }

    private var imageFailure: some View {
        Button { showOriginal = true } label: {
            Label("在原文中查看图片", systemImage: "photo")
                .font(.subheadline)
                .frame(maxWidth: .infinity, minHeight: 76)
                .background(theme.surfaceSecondary, in: RoundedRectangle(cornerRadius: 12))
        }
        .disabled(item.originalPage == nil)
    }

    private func unavailable(_ error: PlatformError) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            if !item.snippet.isEmpty, item.snippet != item.title {
                Text("摘要").font(.subheadline.weight(.semibold)).foregroundStyle(theme.textSecondary)
                prose(item.snippet)
            }
            InlineNotice(text: error.userMessage, kind: .warning)
            HStack {
                SecondaryButton(title: "重试", systemImage: "arrow.clockwise") {
                    attempt += 1
                }
                if error.kind == .loginRequired || error.kind == .challenge {
                    SecondaryButton(title: error.kind == .challenge ? "去验证" : "去登录", systemImage: "person.crop.circle") {
                        openAccounts(item.platform)
                    }
                }
            }
        }
    }

    private func load() async {
        if !recorded {
            recorded = true
            model.recordVisit(target.item)
        }
        guard detail == nil, target.item.contentType.supportsInAppReading else { return }
        failure = nil
        do {
            let loaded = try await model.loadReading(target.item)
            try Task.checkCancellation()
            guard !loaded.blocks.isEmpty else { throw PlatformError(.parse, "没有读到正文，可在平台查看原文。") }
            var blocks = loaded.blocks
            if loaded.item.contentType == .note {
                photos = loaded.imageURLs.compactMap { item.platform.imageURL($0) }
                if photos.isEmpty, let cover = loaded.item.displayCover { photos = [cover] }
                let displayed = Set(photos)
                blocks.removeAll { block in
                    guard case .image(let raw, nil) = block,
                          let url = item.platform.imageURL(raw) else { return false }
                    return displayed.contains(url)
                }
            }
            rows = ReadingRow.makeRows(blocks)
            detail = loaded
        } catch {
            guard !Task.isCancelled else { return }
            failure = error as? PlatformError ?? PlatformError(.network)
        }
    }
}

/// 编号只遍历一次，避免长列表在滚动和更改字号时重复扫描。
struct ReadingRow: Identifiable {
    let id: Int
    let block: ReadingBlock
    let marker: String

    static func makeRows(_ blocks: [ReadingBlock]) -> [ReadingRow] {
        var number = 0
        return blocks.enumerated().map { index, block in
            if case .listItem(true, _) = block { number += 1 }
            else { number = 0 }
            return ReadingRow(id: index, block: block, marker: number > 0 ? "\(number)." : "•")
        }
    }
}

private struct ReadingImage: Identifiable {
    let id = UUID()
    let image: Image
    let caption: String?
}

private struct ReadingImageViewer: View {
    @Environment(\.dismiss) private var dismiss
    let photo: ReadingImage

    var body: some View {
        ZoomableReadingImage(image: photo.image, label: photo.caption ?? "正文图片")
            .background(Color.black, ignoresSafeAreaEdges: .all)
            .overlay(alignment: .topTrailing) {
                CloseReadingImage { dismiss() }
            }
    }
}

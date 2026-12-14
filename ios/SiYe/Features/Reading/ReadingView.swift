// 四野 iOS —— 站内阅读。
//
// 正文按需读取：知乎走签名接口（搜索时已带正文的直接复用，零额外请求）；
// 小红书/抖音走官方页面取数。读取失败保留已有内容与「在原平台打开」入口，
// 不把摘要冒充正文。
//
// 阅读体验的三条底线：
// 1. 字号可调（16–24，默认 18），设置跨启动保留；
// 2. 失败可重试，重试不清空已显示的内容；
// 3. 只渲染解析器产出的块，图片只加载可信 CDN，不加载任意远程代码。

import SwiftUI
import SiYeCore

struct ReadingView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var preferences: AppPreferences
    @Environment(\.theme) private var theme
    @Environment(\.openAccounts) private var openAccounts
    @Environment(\.openURL) private var openURL
    @Environment(\.dismiss) private var dismiss

    let target: ReadingTarget

    @State private var detail: ReadingDetail?
    @State private var isLoading = false
    @State private var failure: PlatformError?
    @State private var showFontControls = false

    private var fontSize: CGFloat { CGFloat(preferences.readerFontSize) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                header
                if let notice = detail?.notice, !notice.isEmpty {
                    InlineNotice(text: notice, kind: detail?.limited == true ? .warning : .info)
                }
                if let failure {
                    failureCard(failure)
                }
                content
                footer
            }
            .padding(.horizontal, Metrics.screenPadding)
            .padding(.bottom, 28)
        }
        .background(theme.background.ignoresSafeArea())
        .navigationTitle(shortTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) { showFontControls.toggle() }
                } label: {
                    Image(systemName: "textformat.size")
                        .foregroundStyle(theme.brand)
                }
                .accessibilityLabel("调整字号")
                Button {
                    if let url = URLSafety.contentURL(target.item.url, platform: target.item.platform) {
                        openURL(url)
                    }
                } label: {
                    Image(systemName: "safari")
                        .foregroundStyle(theme.brand)
                }
                .accessibilityLabel("在平台打开原文")
            }
        }
        .safeAreaInset(edge: .top) {
            if showFontControls {
                fontBar
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .task {
            await load()
        }
    }

    private var shortTitle: String {
        String(target.item.title.prefix(14))
    }

    // MARK: 头部

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                PlatformBadge(platform: target.item.platform)
                if target.item.contentType == .answer, let question = target.item.parentQuestionTitle, !question.isEmpty {
                    Text("·")
                        .foregroundStyle(theme.textTertiary)
                    Text(question)
                        .font(.system(size: 12.5))
                        .foregroundStyle(theme.textSecondary)
                        .lineLimit(2)
                }
                Spacer()
                if detail?.source == .search {
                    Text("搜索已带正文")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(theme.ok)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(theme.ok.opacity(0.12), in: Capsule(style: .continuous))
                }
            }
            Text(detail?.item.title ?? target.item.title)
                .font(.system(size: 22, weight: .bold))
                .foregroundStyle(theme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 10) {
                if let detail, let avatar = detail.authorAvatarURL,
                   let url = URLSafety.httpsURL(avatar, allowedHosts: ["zhimg.com", "zhihu.com", "xhscdn.com", "douyin.com", "douyinstatic.com", "byteimg.com"]) {
                    AsyncImage(url: url) { image in
                        image.resizable().scaledToFill()
                    } placeholder: {
                        Circle().fill(theme.surfaceSecondary)
                    }
                    .frame(width: 28, height: 28)
                    .clipShape(Circle())
                }
                VStack(alignment: .leading, spacing: 1) {
                    if let author = (detail?.item.author ?? target.item.author), !author.isEmpty {
                        Text(author)
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundStyle(theme.textSecondary)
                    }
                    if let headline = detail?.authorDescription, !headline.isEmpty {
                        Text(headline)
                            .font(.system(size: 11.5))
                            .foregroundStyle(theme.textTertiary)
                            .lineLimit(1)
                    }
                }
                Spacer()
                if let published = (detail?.item.publishedText ?? target.item.publishedText) {
                    Text(published)
                        .font(.system(size: 11.5))
                        .foregroundStyle(theme.textTertiary)
                }
            }

            Divider().overlay(theme.separator)
        }
        .padding(.top, 4)
    }

    // MARK: 字号条

    private var fontBar: some View {
        HStack(spacing: 12) {
            Image(systemName: "textformat.size.smaller")
                .font(.system(size: 12))
                .foregroundStyle(theme.textTertiary)
            Slider(
                value: Binding(
                    get: { preferences.readerFontSize },
                    set: { preferences.readerFontSize = $0 }
                ),
                in: 16...24,
                step: 1
            )
            .tint(theme.brand)
            Image(systemName: "textformat.size.larger")
                .font(.system(size: 16))
                .foregroundStyle(theme.textTertiary)
            Text("\(Int(preferences.readerFontSize))")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(theme.textPrimary)
                .monospacedDigit()
                .frame(width: 26)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial)
    }

    // MARK: 正文

    @ViewBuilder
    private var content: some View {
        if isLoading && detail == nil {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(0..<6, id: \.self) { index in
                    RoundedRectangle(cornerRadius: 5)
                        .fill(theme.surfaceSecondary)
                        .frame(height: index == 0 ? 20 : 13)
                        .frame(maxWidth: index % 3 == 2 ? 200 : .infinity, alignment: .leading)
                }
                LoadingRow(text: "正在读取正文…")
            }
            .padding(.top, 4)
        } else if let detail {
            VStack(alignment: .leading, spacing: 14) {
                ForEach(Array(detail.blocks.enumerated()), id: \.offset) { _, block in
                    blockView(block)
                }
            }
        } else if failure == nil {
            EmptyStateView(
                systemImage: "doc.text.magnifyingglass",
                title: "这次没有读到正文",
                message: "可以重试，或前往平台官方页面查看。"
            )
        }
    }

    @ViewBuilder
    private func blockView(_ block: ReadingBlock) -> some View {
        switch block {
        case .paragraph(let text):
            Text(text)
                .font(.system(size: fontSize))
                .foregroundStyle(theme.textPrimary)
                .lineSpacing(fontSize * 0.42)
                .fixedSize(horizontal: false, vertical: true)
        case .heading(let level, let text):
            Text(text)
                .font(.system(size: fontSize + (level <= 2 ? 5 : 3), weight: .bold))
                .foregroundStyle(theme.textPrimary)
                .padding(.top, 6)
                .fixedSize(horizontal: false, vertical: true)
        case .quote(let text):
            HStack(alignment: .top, spacing: 10) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(theme.brand.opacity(0.55))
                    .frame(width: 3)
                Text(text)
                    .font(.system(size: fontSize - 1))
                    .foregroundStyle(theme.textSecondary)
                    .lineSpacing(fontSize * 0.4)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 2)
        case .code(let text):
            Text(text)
                .font(.system(size: fontSize - 2, design: .monospaced))
                .foregroundStyle(theme.textPrimary)
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(theme.surfaceSecondary, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .textSelection(.enabled)
        case .listItem(let ordered, let text):
            HStack(alignment: .top, spacing: 8) {
                Text(ordered ? "•" : "•")
                    .font(.system(size: fontSize))
                    .foregroundStyle(theme.brand)
                Text(text)
                    .font(.system(size: fontSize))
                    .foregroundStyle(theme.textPrimary)
                    .lineSpacing(fontSize * 0.42)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.leading, 2)
        case .image(let urlString, let caption):
            VStack(spacing: 6) {
                if let url = URLSafety.httpsURL(urlString, allowedHosts: imageHosts) {
                    AsyncImage(url: url) { phase in
                        switch phase {
                        case .success(let image):
                            image.resizable().scaledToFit()
                        case .failure:
                            imagePlaceholder
                        case .empty:
                            ZStack {
                                theme.surfaceSecondary
                                ProgressView().tint(theme.textTertiary)
                            }
                            .frame(height: 160)
                        @unknown default:
                            imagePlaceholder
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                if let caption, !caption.isEmpty {
                    Text(caption)
                        .font(.system(size: 12))
                        .foregroundStyle(theme.textTertiary)
                }
            }
        case .notice(let text):
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "info.circle")
                    .font(.system(size: 13))
                    .foregroundStyle(theme.textTertiary)
                Text(text)
                    .font(.system(size: 13))
                    .foregroundStyle(theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(theme.surfaceSecondary.opacity(0.7), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
    }

    private var imagePlaceholder: some View {
        ZStack {
            theme.surfaceSecondary
            Image(systemName: "photo")
                .font(.system(size: 24))
                .foregroundStyle(theme.textTertiary)
        }
        .frame(height: 160)
    }

    private var imageHosts: [String] {
        switch target.item.platform {
        case .zhihu: ["zhimg.com", "zhihu.com"]
        case .xhs: ["xhscdn.com"]
        case .douyin: DouyinWebParser.mediaHosts
        case .bilibili: ["hdslb.com", "bilibili.com"]
        }
    }

    // MARK: 失败与页脚

    private func failureCard(_ failure: PlatformError) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            InlineNotice(text: failure.userMessage, kind: failure.kind == .loginRequired ? .warning : .error)
            HStack(spacing: 8) {
                SecondaryButton(title: "重试", systemImage: "arrow.clockwise") {
                    Task { await load(force: true) }
                }
                if failure.kind == .loginRequired {
                    SecondaryButton(title: "去登录", systemImage: "person.crop.circle") {
                        openAccounts(target.item.platform)
                    }
                }
                if let url = URLSafety.contentURL(target.item.url, platform: target.item.platform) {
                    SecondaryButton(title: "打开原文", systemImage: "safari") {
                        openURL(url)
                    }
                }
            }
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider().overlay(theme.separator)
            Text("正文来自 \(target.item.platform.displayName) 官方页面或接口，四野不做二次改写。内容版权归原作者与平台所有。")
                .font(.system(size: 11.5))
                .foregroundStyle(theme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
            if let detail, detail.limited {
                Text("这条内容在平台侧被标记为受限，可能不是完整正文。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(theme.warning)
            }
        }
        .padding(.top, 8)
    }

    // MARK: 加载

    private func load(force: Bool = false) async {
        if isLoading { return }
        if detail != nil && !force { return }
        isLoading = true
        failure = nil
        do {
            let loaded = try await model.loadReading(target.item)
            withAnimation(.easeIn(duration: 0.15)) {
                detail = loaded
            }
        } catch let error as PlatformError {
            // 失败时保留已显示的正文（如果有），只加一条错误提示。
            failure = error
        } catch {
            failure = PlatformError(.network)
        }
        isLoading = false
    }
}

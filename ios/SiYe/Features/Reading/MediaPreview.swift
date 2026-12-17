import SwiftUI
import SiYeCore

/// 保留播放位置。滚动简介或拉出评论面板时，不会重新创建播放器。
struct VideoPreview: View {
    @Environment(\.theme) private var theme
    let item: SearchItem
    let player: URL
    let showOriginal: () -> Void
    let showComments: () -> Void

    var body: some View {
        GeometryReader { geometry in
            let width = min(geometry.size.width, 980, max(210, geometry.size.height * 1.1))
            VStack(spacing: 0) {
                MediaPreview(item: item, url: player, showOriginal: showOriginal)
                    .frame(width: width, height: width * 9 / 16)
                    .clipped()
                    .frame(maxWidth: .infinity)
                    .background(.black, ignoresSafeAreaEdges: [])
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        HStack(spacing: 10) {
                            PlatformGlyph(platform: item.platform, size: 24)
                            Text(item.author.flatMap { $0.isEmpty ? nil : $0 } ?? item.platform.displayName)
                                .font(.subheadline.weight(.medium))
                            Spacer()
                            if let date = item.publishedText {
                                Text(date).font(.footnote).foregroundStyle(theme.textSecondary)
                            }
                        }
                        Text(item.title)
                            .font(.title2.bold())
                            .lineSpacing(3)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                            .accessibilityAddTraits(.isHeader)
                            .accessibilityIdentifier("readerTitle")
                        HStack(spacing: 16) {
                            if let plays = item.metrics[MetricKey.viewCount.rawValue] {
                                Label(MetricFormatter.compact(plays), systemImage: "play.rectangle")
                                    .accessibilityLabel("播放 \(plays) 次")
                            }
                            if let likes = item.metrics[MetricKey.likeCount.rawValue] {
                                Label(MetricFormatter.compact(likes), systemImage: "hand.thumbsup")
                                    .accessibilityLabel("点赞 \(likes) 次")
                            }
                            if let duration = item.durationText {
                                Label(duration, systemImage: "clock")
                                    .accessibilityLabel("时长 \(duration)")
                            }
                        }
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(theme.textSecondary)
                        if !item.snippet.isEmpty, item.snippet != item.title {
                            Text(item.snippet)
                                .lineSpacing(5)
                                .foregroundStyle(theme.textSecondary)
                                .textSelection(.enabled)
                        }
                        Divider()
                        Button(action: showComments) {
                            HStack {
                                Text("评论").font(.headline)
                                if let count = item.metrics[MetricKey.commentCount.rawValue], count > 0 {
                                    Text(MetricFormatter.compact(count)).font(.subheadline)
                                }
                                Spacer()
                                Image(systemName: "chevron.forward").font(.footnote.weight(.medium))
                                    .foregroundStyle(theme.textSecondary)
                            }
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("videoComments")
                    }
                    .foregroundStyle(theme.textPrimary)
                    .padding(20)
                    .frame(maxWidth: 710, alignment: .leading)
                    .frame(maxWidth: .infinity)
                }
            }
        }
    }
}

/// 直接使用官方页面，网站的访问权限、播放器和清晰度设置均保留。
struct MediaPreview: View {
    @Environment(\.theme) private var theme
    let item: SearchItem
    let url: URL?
    let showOriginal: () -> Void
    @State private var state = OfficialWebView.BrowserState()
    @State private var attempt = 0
    @State private var mobileFallback = false

    var body: some View {
        if let url {
            let video = XHSVideoPages(item)
            ZStack {
                if let failure = state.failure {
                    VStack(spacing: 10) {
                        Text(failure).font(.subheadline).multilineTextAlignment(.center)
                        HStack(spacing: 18) {
                            Button("重新载入") {
                                mobileFallback = false
                                state = OfficialWebView.BrowserState()
                                attempt += 1
                            }
                            if (video != nil || url != item.originalPage), item.originalPage != nil {
                                Button("查看原文", action: showOriginal)
                            }
                        }
                        .frame(minHeight: 44)
                    }
                    .padding(.horizontal)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(theme.surfaceSecondary)
                } else {
                    if state.loading, item.inlinePlayerURL != nil, let cover = item.displayCover {
                        RemoteCover(url: cover, platform: item.platform, cornerRadius: 0)
                    }
                    OfficialWebView(platform: item.platform, url: mobileFallback ? (video?.mobile ?? url) : url,
                                    forLogin: false, desktopMode: video != nil && !mobileFallback,
                                    xhsVideoID: video?.id, state: $state)
                        .id(attempt)
                    if state.loading {
                        // 网页可能已经可以交互，但视频还在缓冲。保持中央播放键可见。
                        ProgressView("正在载入")
                            .labelsHidden()
                            .controlSize(.small)
                            .padding(8)
                            .background(.regularMaterial, in: Circle())
                            .padding(10)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                            .accessibilityIdentifier("mediaLoading")
                            .allowsHitTesting(false)
                    }
                }
            }
            .onChange(of: state.videoMissing) { _, missing in
                guard missing, video != nil else { return }
                if mobileFallback {
                    state = OfficialWebView.BrowserState(loading: false, failure: "小红书暂时无法打开这条视频，请重新搜索或查看原文")
                } else {
                    #if DEBUG || SIYE_FEEDBACK
                    FeedbackLog.record("xhs video retry mobile")
                    #endif
                    mobileFallback = true
                    state = OfficialWebView.BrowserState()
                    attempt += 1
                }
            }
        } else {
            ContentUnavailableView("原文链接不可用", systemImage: "link.badge.plus")
        }
    }
}

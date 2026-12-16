import SwiftUI
import SiYeCore

/// 搜索、收藏和历史共用内容入口。操作区与正文同级，避免嵌套按钮拦截点按。
struct ItemCard: View {
    @Environment(\.theme) private var theme
    @Environment(\.dynamicTypeSize) private var typeSize

    let item: SearchItem
    var grid = false
    var note = ""
    var dateInfo: String?
    let onOpen: () -> Void
    let onDetail: () -> Void

    private var separateActions: Bool { grid || typeSize.isAccessibilitySize }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: onOpen) {
                VStack(alignment: .leading, spacing: 9) {
                    if grid, let url = item.displayCover { cover(url) }
                    source
                    HStack(alignment: .top, spacing: 12) {
                        headline
                        if !grid, !typeSize.isAccessibilitySize, let url = item.displayCover {
                            cover(url).frame(width: 104)
                        }
                    }
                    .frame(maxHeight: grid ? .infinity : nil, alignment: .topLeading)
                    if !note.isEmpty {
                        Label(note, systemImage: "note.text")
                            .font(.subheadline)
                            .foregroundStyle(theme.brand)
                            .lineLimit(3)
                    }
                    if separateActions { summary }
                }
                .padding(.top, 14)
                .padding(.horizontal, grid ? 12 : 14)
                .padding(.bottom, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("open.\(item.id)")
            .accessibilityHint(item.supportsInAppReading ? "打开阅读" : "打开详情")

            HStack(spacing: 0) {
                if !separateActions {
                    summary
                    Spacer(minLength: 0)
                }
                SaveButtons(item: item)
                Button(action: onDetail) {
                    Image(systemName: "ellipsis")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(theme.textSecondary)
                        .frame(width: Metrics.minTap, height: Metrics.minTap)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("查看详情")
                .accessibilityIdentifier("detail.\(item.id)")
            }
            .padding(.leading, grid ? 0 : 14)
            .padding(.trailing, grid ? 0 : 4)
            .frame(maxWidth: .infinity)
            .padding(.bottom, 3)
        }
        .background(theme.surface, in: RoundedRectangle(cornerRadius: Metrics.cardRadius))
        .overlay { RoundedRectangle(cornerRadius: Metrics.cardRadius).strokeBorder(theme.separator, lineWidth: 0.5) }
    }

    private var source: some View {
        HStack(spacing: 6) {
            PlatformBadge(platform: item.platform, compact: grid)
                .layoutPriority(1)
            if !grid, !typeSize.isAccessibilitySize, let author = item.author, !author.isEmpty {
                Text(author).lineLimit(1)
            }
            Spacer(minLength: 0)
            if let date = dateInfo ?? item.publishedText {
                Text(date).lineLimit(1).layoutPriority(0.5)
            }
        }
        .font(.caption)
        .foregroundStyle(theme.textSecondary)
    }

    private var headline: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(item.title.isEmpty ? item.contentType.displayName : item.title)
                .font(.headline)
                .foregroundStyle(theme.textPrimary)
                .lineLimit(typeSize.isAccessibilitySize ? nil : (grid ? 3 : 2))
            if (grid || typeSize.isAccessibilitySize), let author = item.author, !author.isEmpty {
                Text(author).font(.caption).foregroundStyle(theme.textSecondary).lineLimit(1)
            }
            if !item.snippet.isEmpty, item.snippet != item.title, note.isEmpty,
               !grid || item.displayCover == nil {
                Text(item.snippet)
                    .font(.subheadline)
                    .foregroundStyle(theme.textSecondary)
                    .lineLimit(grid ? 3 : 2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var summary: some View {
        let video = item.contentType == .video && (item.displayCover == nil || typeSize.isAccessibilitySize)
        let duration = video ? item.durationText : nil
        return Group {
            if let metric = item.primaryMetric {
                let count = MetricFormatter.compact(metric.value)
                let suffix = duration.map { " · \($0)" } ?? (video && metric.key != .viewCount ? " · 视频" : "")
                Label(count + suffix, systemImage: metric.key.symbolName)
                    .accessibilityLabel("\(metric.key.displayName) \(metric.value)" + (duration.map { "，时长 \($0)" } ?? ""))
            } else if video {
                Label(duration ?? "视频", systemImage: "play.circle")
                    .accessibilityLabel(duration.map { "视频，时长 \($0)" } ?? "视频")
            } else {
                Text(item.contentType.displayName)
            }
        }
        .font(.footnote)
        .foregroundStyle(theme.textSecondary)
        .monospacedDigit()
    }

    private func cover(_ url: URL) -> some View {
        RemoteCover(url: url, platform: item.platform, aspectRatio: grid ? 1.5 : 1.35)
            .overlay(alignment: .bottomTrailing) {
                if item.contentType == .video {
                    Label(item.durationText ?? "视频", systemImage: "play.fill")
                        .font(.caption2.weight(.semibold))
                        .lineLimit(1)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(.black.opacity(0.7), in: Capsule())
                        .padding(5)
                }
            }
    }
}

struct LibraryRoute {
    var detail: SearchItem?
    var reading: ReadingTarget?

    mutating func open(_ item: SearchItem) {
        if item.supportsInAppReading { reading = ReadingTarget(item: item) }
        else { detail = item }
    }
}

extension View {
    func libraryDestinations(_ route: Binding<LibraryRoute>) -> some View {
        navigationDestination(item: route.reading) { target in
            ReadingView(target: target)
        }
        .sheet(item: route.detail) { item in
            ItemDetailSheet(item: item, onOpenReading: {
                route.wrappedValue.detail = nil
                route.wrappedValue.reading = ReadingTarget(item: item)
            })
        }
    }
}

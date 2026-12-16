import SwiftUI
import SiYeCore

/// 点内容进入浏览页。时钟是独立按钮，快速标记时不会触发播放或记录一次浏览。
struct ItemCard: View {
    @Environment(\.theme) private var theme
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .subheadline) private var twoLines: CGFloat = 40

    let item: SearchItem
    var grid = false
    var note = ""
    var dateInfo: String?
    let onOpen: () -> Void

    private var title: String { item.title.isEmpty ? item.contentType.displayName : item.title }
    private var author: String { item.author.flatMap { $0.isEmpty ? nil : $0 } ?? item.platform.displayName }

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            Button(action: onOpen) {
                VStack(alignment: .leading, spacing: 0) {
                    if grid { tile } else { row }
                    HStack(spacing: 6) {
                        PlatformGlyph(platform: item.platform, size: grid ? 15 : 17)
                        Text(author).lineLimit(1)
                        if !grid, !typeSize.isAccessibilitySize, let published = dateInfo ?? item.publishedText {
                            Text("·").accessibilityHidden(true)
                            Text(published).lineLimit(1).layoutPriority(0.5)
                        }
                        Spacer(minLength: 0)
                    }
                    .font(.caption)
                    .foregroundStyle(theme.textSecondary)
                    .padding(.leading, grid ? 10 : 13)
                    .padding(.trailing, 46)
                    .frame(minHeight: Metrics.minTap)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("open.\(item.id)")
            .accessibilityLabel(accessibilitySummary)
            .accessibilityHint(item.contentType == .video ? "打开视频" : "查看内容")

            SaveButtons(item: item, laterOnly: true)
                .padding(.trailing, 2)
        }
        .background(theme.surface)
        .clipShape(RoundedRectangle(cornerRadius: Metrics.cardRadius))
        .overlay {
            RoundedRectangle(cornerRadius: Metrics.cardRadius).strokeBorder(theme.separator, lineWidth: 0.5)
                .allowsHitTesting(false)
        }
    }

    private var accessibilitySummary: String {
        var parts = [item.platform.displayName, item.contentType.displayName, title]
        if let author = item.author { parts.append(author) }
        if let duration = item.durationText { parts.append("时长 \(duration)") }
        if let metric = item.primaryMetric { parts.append("\(metric.key.displayName) \(metric.value)") }
        if let dateInfo { parts.append(dateInfo) }
        if !note.isEmpty { parts.append("备注 \(note)") }
        return parts.joined(separator: "，")
    }

    @ViewBuilder
    private var tile: some View {
        if let url = item.displayCover {
            RemoteCover(url: url, platform: item.platform, aspectRatio: 1.25, cornerRadius: 0)
                .overlay(alignment: .bottom) { coverInfo }
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(theme.textPrimary)
                .lineSpacing(2)
                .lineLimit(2)
                .frame(maxWidth: .infinity, minHeight: twoLines, maxHeight: .infinity, alignment: .topLeading)
                .padding(.horizontal, 10)
                .padding(.top, 9)
        } else {
            // 纯文本回答以标题做封面，不拿头像或其他作品配图。
            ZStack {
                LinearGradient(colors: [theme.brandSoft, theme.surfaceSecondary],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                VStack(alignment: .leading, spacing: 9) {
                    Image(systemName: item.contentType == .video ? "play.fill" : "quote.opening")
                        .font(.headline)
                        .foregroundStyle(theme.brand)
                    Text(title)
                        .font(.headline)
                        .lineSpacing(3)
                        .lineLimit(4)
                        .foregroundStyle(theme.textPrimary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(13)
            }
            .aspectRatio(1.25, contentMode: .fit)
            VStack(alignment: .leading, spacing: 4) {
                if !item.snippet.isEmpty, item.snippet != title {
                    Text(item.snippet).font(.subheadline).lineLimit(2)
                } else {
                    HStack(spacing: 8) {
                        Text(item.contentType.displayName)
                        if let duration = item.durationText { Text(duration).monospacedDigit() }
                    }
                    if let metric = item.primaryMetric { metricLabel(metric) }
                }
            }
            .font(.footnote)
            .foregroundStyle(theme.textSecondary)
            .frame(maxWidth: .infinity, minHeight: twoLines, maxHeight: .infinity, alignment: .topLeading)
            .padding(.horizontal, 10)
            .padding(.top, 9)
        }
    }

    @ViewBuilder
    private var coverInfo: some View {
        if item.contentType == .video || item.primaryMetric != nil {
            HStack(spacing: 4) {
                if let metric = item.primaryMetric { metricLabel(metric) }
                Spacer(minLength: 0)
                if item.contentType == .video {
                    if let duration = item.durationText {
                        Text(duration).monospacedDigit()
                    } else {
                        Image(systemName: "play.fill")
                    }
                }
            }
            .lineLimit(1)
            .font(.caption.weight(.medium))
            .foregroundStyle(.white)
            .padding(.horizontal, 9)
            .padding(.bottom, 7)
            .padding(.top, 20)
            .background(LinearGradient(colors: [.clear, .black.opacity(0.68)], startPoint: .top, endPoint: .bottom))
        }
    }

    private var row: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 12))
        return layout {
            if let url = item.displayCover {
                RemoteCover(url: url, platform: item.platform, aspectRatio: typeSize.isAccessibilitySize ? 1.6 : 1.28)
                    .frame(width: typeSize.isAccessibilitySize ? nil : 114)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text(title)
                    .font(.headline)
                    .foregroundStyle(theme.textPrimary)
                    .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                if !note.isEmpty {
                    Label(note, systemImage: "note.text").foregroundStyle(theme.brand).lineLimit(3)
                } else if !item.snippet.isEmpty, item.snippet != title {
                    Text(item.snippet).lineLimit(2)
                }
                HStack(spacing: 10) {
                    if let metric = item.primaryMetric { metricLabel(metric) }
                    else { Text(item.contentType.displayName) }
                    if let duration = item.durationText { Text(duration).monospacedDigit() }
                    if typeSize.isAccessibilitySize, let date = dateInfo { Text(date) }
                }
                .font(.footnote)
            }
            .font(.subheadline)
            .foregroundStyle(theme.textSecondary)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding([.horizontal, .top], 12)
    }

    private func metricLabel(_ metric: (key: MetricKey, value: Int)) -> some View {
        HStack(spacing: 4) {
            Image(systemName: metric.key.symbolName)
            Text(MetricFormatter.compact(metric.value))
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

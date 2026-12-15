import SwiftUI
import SiYeCore

extension SearchItem {
    var originalPage: URL? { URLSafety.contentURL(url, platform: platform) }

    var imageHosts: [String] {
        switch platform {
        case .xhs: ["xhscdn.com"]
        case .douyin: DouyinWebParser.mediaHosts
        case .zhihu: ["zhimg.com", "zhihu.com"]
        case .bilibili: ["hdslb.com", "bilibili.com"]
        }
    }

    var displayCover: URL? {
        URLSafety.httpsURL(coverURL, allowedHosts: imageHosts)
    }
}

/// 结果、详情、阅读与资料库使用同一组操作，移除最后一份有备注的内容前需要确认。
struct SaveButtons: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.theme) private var theme
    let item: SearchItem
    @State private var confirmUnstar = false
    @State private var confirmRemoveLater = false

    var body: some View {
        let entry = model.library.entry(for: item)
        let favorite = entry?.saved == true
        let later = entry?.watchLater == true
        HStack(spacing: 0) {
            Button {
                if favorite { confirmUnstar = true }
                else { model.toggleFavorite(item) }
            } label: {
                actionIcon(favorite ? "star.fill" : "star", active: favorite)
            }
            .accessibilityLabel(favorite ? "取消收藏" : "加入收藏")
            .accessibilityValue(favorite ? "已收藏" : "未收藏")
            .accessibilityIdentifier("favorite.\(item.id)")
            .confirmationDialog("取消收藏？", isPresented: $confirmUnstar, titleVisibility: .visible) {
                Button("取消收藏", role: .destructive) { model.removeFavorite(item) }
                Button("保留", role: .cancel) {}
            } message: {
                Text(model.removalMessage(for: item))
            }

            Button {
                if later && !favorite && entry?.note.isEmpty == false {
                    confirmRemoveLater = true
                } else {
                    model.toggleWatchLater(item)
                }
            } label: {
                actionIcon(later ? "clock.fill" : "clock", active: later)
            }
            .accessibilityLabel(later ? "移出稍后再看" : "加入稍后再看")
            .accessibilityValue(later ? "已加入" : "未加入")
            .accessibilityIdentifier("later.\(item.id)")
            .confirmationDialog("移出稍后再看？", isPresented: $confirmRemoveLater, titleVisibility: .visible) {
                Button("移出并删除备注", role: .destructive) { model.toggleWatchLater(item) }
                Button("保留", role: .cancel) {}
            } message: {
                Text("这条内容尚未收藏。移出后将同时删除备注。")
            }
        }
        .buttonStyle(.plain)
    }

    private func actionIcon(_ icon: String, active: Bool) -> some View {
        Image(systemName: icon)
            .font(.body.weight(.medium))
            .foregroundStyle(active ? theme.brand : theme.textSecondary)
            .frame(width: Metrics.minTap, height: Metrics.minTap)
            .contentShape(Rectangle())
    }
}

struct ItemShareButton: View {
    let item: SearchItem

    var body: some View {
        if let url = item.publicURL {
            ShareLink(item: url, subject: Text(item.title)) {
                Image(systemName: "square.and.arrow.up")
                    .frame(width: Metrics.minTap, height: Metrics.minTap)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("分享公开链接")
            .accessibilityIdentifier("share.\(item.id)")
        }
    }
}

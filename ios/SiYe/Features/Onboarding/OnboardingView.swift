import SwiftUI

struct OnboardingView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var showLicense = false

    var body: some View {
        NavigationStack {
            List {
                Section("搜索") {
                    tip("square.grid.2x2", "选择平台", "点首页图标切换平台，再回车或点箭头搜索。热搜词也会使用当前选择。")
                    tip("line.3.horizontal.decrease", "缩小范围", "结果页可按平台、内容形式和关键词筛选。排除词会隐藏含有这些词的结果。")
                    tip("person.crop.circle", "登录与重试", "需要登录时打开对应平台的官方页面。其他平台返回的内容可以继续看。")
                }
                Section("浏览与保存") {
                    tip("clock", "稍后再看", "点卡片右下角的时钟即可保存。回到「收藏」里的「稍后再看」继续浏览。")
                    tip("play.rectangle", "看视频与图文", "点封面或标题进入浏览页。多图笔记可左右滑动，点图片能放大。点气泡查看评论。")
                    tip("star", "整理收藏", "在浏览页点星标收藏。点右上角的省略号，在详情里写备注、选收藏夹。")
                    tip("square.and.arrow.up", "导出备份", "在收藏页导出文件，通过系统文件 App 保存。更换设备或重新安装前，请先备份。")
                }
                Section {
                    Button("查看项目许可证") { showLicense = true }
                }
            }
            .navigationTitle("使用指南")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
            .sheet(isPresented: $showLicense) { LicenseTextView() }
        }
    }

    private func tip(_ symbol: String, _ title: String, _ detail: String) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.headline)
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
            }
        } icon: {
            Image(systemName: symbol)
        }
        .padding(.vertical, 5)
        .accessibilityElement(children: .combine)
    }
}

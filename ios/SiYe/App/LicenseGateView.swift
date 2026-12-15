import SwiftUI

struct LicenseGateView: View {
    @Environment(\.theme) private var theme
    let onDecision: (Bool) -> Void
    @State private var declined = false
    @State private var showLicense = false

    var body: some View {
        if declined {
            ContentUnavailableView {
                Label("尚未开始使用", systemImage: "pause.circle")
            } description: {
                Text("你可以随时回来查看使用须知。")
            } actions: {
                Button("返回查看", action: { declined = false }).buttonStyle(.borderedProminent)
            }
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    ZStack(alignment: .leading) {
                        Landscape().frame(height: 150)
                        VStack(alignment: .leading, spacing: 8) {
                            Text("欢迎来到")
                                .font(.headline)
                                .foregroundStyle(theme.textSecondary)
                            Text("四野")
                                .font(.system(.largeTitle, design: .serif, weight: .heavy))
                                .tracking(4)
                        }
                        .padding(.leading, 22)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))

                    VStack(alignment: .leading, spacing: 20) {
                        point("magnifyingglass", "从一个关键词出发",
                              "同时搜索小红书、抖音、B站和知乎。搜索词会发给你选中的平台，首页热搜来自各平台的公开榜单。")
                        point("person.crop.circle", "在官方页面登录",
                              "登录与验证由你本人完成。四野使用本机网页登录状态，不保存你的账号密码。")
                        point("iphone", "收藏与历史留在本机",
                              "卸载应用会丢失本机记录。重要收藏可以从收藏页导出备份。")
                        point("book.closed", "仅限个人非商业学习",
                              "本项目基于 MediaCrawler，请遵守项目许可证和平台条款。禁止批量采集、绕过限制或侵权使用。")
                    }
                    .padding(.horizontal, 6)

                    Button { showLicense = true } label: {
                        Label("查看项目许可证", systemImage: "doc.text")
                            .font(.subheadline.weight(.medium))
                            .frame(minHeight: Metrics.minTap)
                    }
                    .accessibilityIdentifier("openLicense")
                    .padding(.horizontal, 6)
                }
                .frame(maxWidth: 580)
                .padding(.horizontal, 20)
                .padding(.vertical, 14)
                .frame(maxWidth: .infinity)
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 4) {
                    PrimaryButton(title: "同意并开始使用") { onDecision(true) }
                        .accessibilityIdentifier("acceptLicenseButton")
                    Button("暂不接受") { declined = true }
                        .font(.subheadline)
                        .foregroundStyle(theme.textSecondary)
                        .frame(minHeight: Metrics.minTap)
                        .accessibilityIdentifier("declineLicenseButton")
                }
                .frame(maxWidth: 580)
                .padding(.horizontal, 20)
                .padding(.top, 12)
                .frame(maxWidth: .infinity)
                .background(.regularMaterial)
            }
            .sheet(isPresented: $showLicense) { LicenseTextView() }
        }
    }

    private func point(_ symbol: String, _ title: String, _ body: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol)
                .font(.headline)
                .foregroundStyle(theme.brand)
                .frame(width: 34, height: 34)
                .background(theme.brandSoft, in: RoundedRectangle(cornerRadius: 11))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.headline).foregroundStyle(theme.textPrimary)
                Text(body).font(.subheadline).foregroundStyle(theme.textSecondary).lineSpacing(3)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}

struct LicenseTextView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                if let url = Bundle.main.url(forResource: "LICENSE", withExtension: "txt"),
                   let text = try? String(contentsOf: url, encoding: .utf8) {
                    Text(verbatim: text)
                        .font(.callout)
                        .lineSpacing(4)
                        .textSelection(.enabled)
                        .padding()
                        .frame(maxWidth: 680, alignment: .leading)
                } else {
                    ContentUnavailableView("无法读取项目许可证", systemImage: "doc.text")
                }
            }
            .navigationTitle("项目许可证")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }.accessibilityIdentifier("closeLicense")
                }
            }
        }
    }
}

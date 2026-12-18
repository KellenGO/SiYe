#if DEBUG || SIYE_FEEDBACK
import SwiftUI
import UIKit
import SiYeCore

/// 只保留当前进程的状态变化。禁止传入原始错误、页面地址、用户输入和账号资料。
@MainActor
enum FeedbackLog {
    private(set) static var lines: [String] = []

    static func record(_ event: String) {
        lines.append("\(Date().ISO8601Format()) \(event)")
        if lines.count > 60 { lines.removeFirst(lines.count - 60) }
    }

    static func summary(_ state: PlatformSearchState) -> String {
        let failure = state.failure.map { " error=\($0.kind.rawValue)" } ?? ""
        return "\(state.platform.rawValue) \(state.status.rawValue) page=\(state.page) count=\(state.resultCount)\(failure)"
    }

    enum ReaderPanel: String {
        case comments = "评论"
        case original = "原文"
        case details = "详情"
        case image = "大图"
    }

    static func readingPage(_ item: SearchItem, panel: ReaderPanel?) -> String {
        let page = "\(item.platform.displayName) · \(item.contentType.displayName)"
        return panel.map { page + " · " + $0.rawValue } ?? page
    }

    static func commentSummary(_ page: CommentPage, platform: Platform) -> String {
        let replies = page.comments.reduce(0) { $0 + $1.replies.count }
        let ungrouped = page.comments.filter(\.isReply).count
        return "comments \(platform.rawValue) roots=\(page.comments.count - ungrouped) replies=\(replies) ungrouped=\(ungrouped)"
    }

    static func report(_ model: AppModel, window: UIWindow, modal: Bool) -> String {
        let info = Bundle.main.infoDictionary ?? [:]
        let version = info["CFBundleShortVersionString"] as? String ?? "?"
        let build = info["CFBundleVersion"] as? String ?? "?"
        let revision = info["SiYeRevision"] as? String ?? "local"
        let size = window.bounds.size
        let device = UIDevice.current
        let statuses = Platform.allCases.map { platform in
            let account = model.sessionStatuses[platform] ?? .unknown
            let search = model.searchSnapshot.states[platform].map { summary($0) } ?? "\(platform.rawValue) idle"
            return "\(search) session=\(account.rawValue)"
        }
        return """
        四野 \(version) (\(build)) \(revision) · \(Date().ISO8601Format())
        \(device.model) · \(device.systemName) \(device.systemVersion) · \(Int(size.width))×\(Int(size.height)) pt
        页面 \(model.feedbackReader?.page ?? model.feedbackPage) · 弹窗 \(modal ? "有" : "无")
        最近搜索与当前会话
        \(statuses.joined(separator: "\n"))

        最近事件（UTC）
        \(lines.joined(separator: "\n"))
        """
    }
}

/// 独立于导航栈和登录弹窗，不抢主窗口焦点。
struct FeedbackAnchor: UIViewRepresentable {
    let model: AppModel

    func makeUIView(context: Context) -> Anchor {
        let anchor = Anchor()
        anchor.model = model
        return anchor
    }

    func updateUIView(_ view: Anchor, context: Context) {}

    final class Anchor: UIView {
        weak var model: AppModel?
        private var overlay: ButtonWindow?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            overlay?.isHidden = true
            overlay = nil
            guard let scene = window?.windowScene else { return }
            let floating = ButtonWindow(windowScene: scene)
            let controller = UIViewController()
            controller.view.backgroundColor = .clear
            floating.rootViewController = controller
            floating.backgroundColor = .clear
            floating.windowLevel = UIWindow.Level(rawValue: UIWindow.Level.normal.rawValue + 1)
            let button = floating.button
            button.configuration = .filled()
            button.configuration?.image = UIImage(systemName: "ladybug.fill")
            button.configuration?.cornerStyle = .capsule
            button.accessibilityLabel = "反馈问题"
            button.accessibilityIdentifier = "feedback.open"
            button.addTarget(self, action: #selector(openReport), for: .touchUpInside)
            button.addGestureRecognizer(UIPanGestureRecognizer(target: floating, action: #selector(ButtonWindow.drag(_:))))
            controller.view.addSubview(button)
            overlay = floating
            floating.isHidden = false
        }

        @objc private func openReport() {
            guard let model, let window, var presenter = window.rootViewController else { return }
            while let next = presenter.presentedViewController { presenter = next }
            guard !presenter.isBeingDismissed, !(presenter is UIAlertController) else { return }
            let report = FeedbackLog.report(model, window: window, modal: presenter.presentingViewController != nil)
            let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: false)
            }
            let view = FeedbackForm(report: report, screenshot: image) { [weak self] in
                self?.overlay?.isHidden = false
            }
            overlay?.isHidden = true
            presenter.present(UIHostingController(rootView: view), animated: true)
        }
    }

    final class ButtonWindow: UIWindow {
        let button = UIButton(type: .system)
        private var position: CGPoint?

        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
            guard let hit = super.hitTest(point, with: event), hit === button || hit.isDescendant(of: button) else { return nil }
            return hit
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            let area = bounds.inset(by: safeAreaInsets).insetBy(dx: 30, dy: 30)
            let point = position ?? CGPoint(x: area.maxX, y: area.midY)
            button.bounds.size = CGSize(width: 44, height: 44)
            button.center = CGPoint(x: min(area.maxX, max(area.minX, point.x)),
                                    y: min(area.maxY, max(area.minY, point.y)))
        }

        @objc func drag(_ gesture: UIPanGestureRecognizer) {
            position = gesture.location(in: self)
            setNeedsLayout()
        }
    }
}

private struct FeedbackForm: View {
    let report: String
    let screenshot: UIImage
    let closed: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var steps = ""
    @State private var expected = ""
    @State private var actual = ""
    @State private var includeImage = false
    @State private var export: FeedbackExport?
    @State private var shareError = false
    @State private var copied = false

    private var text: String {
        "复现步骤\n\(steps)\n预期结果\n\(expected)\n实际情况\n\(actual)\n\n\(report)"
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("问题描述（可选）") {
                    TextField("做了哪些操作", text: $steps, axis: .vertical)
                    TextField("预期结果", text: $expected, axis: .vertical)
                    TextField("实际发生了什么", text: $actual, axis: .vertical)
                }
                Section {
                    Toggle("分享时附上当前截图", isOn: $includeImage)
                    if includeImage {
                        Image(uiImage: screenshot).resizable().scaledToFit()
                    }
                } footer: {
                    Text("截图可能包含账号、二维码或私人内容，请检查后再分享。报告不会自动上传。")
                }
                Section("诊断信息") {
                    Text(report).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                }
            }
            .navigationTitle("反馈问题")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
                ToolbarItemGroup(placement: .bottomBar) {
                    Button(copied ? "已复制" : "复制文本") {
                        UIPasteboard.general.string = text
                        copied = true
                    }
                    Spacer()
                    Button("分享报告", systemImage: "square.and.arrow.up") {
                        let png = includeImage ? screenshot.pngData() : nil
                        guard !includeImage || png != nil else { shareError = true; return }
                        do {
                            export = try FeedbackExport(text: text, png: png)
                        } catch {
                            shareError = true
                        }
                    }
                }
            }
            .sheet(item: $export) { files in
                FeedbackShare(files: files)
            }
            .alert("无法生成反馈文件", isPresented: $shareError) {
                Button("好", role: .cancel) {}
            } message: {
                Text("请检查剩余空间，或直接复制文本。")
            }
        }
        .onChange(of: text) { copied = false }
        .onDisappear(perform: closed)
    }
}

/// 分享文件地址，让接收方直接得到 UTF-8 文本和可选的 PNG。每次分享使用独立的临时目录。
final class FeedbackExport: Identifiable, Sendable {
    private let directory: URL
    let urls: [URL]

    init(text: String, png: Data?) throws {
        let manager = FileManager.default
        directory = manager.temporaryDirectory.appendingPathComponent("SiYe-Feedback-\(UUID().uuidString)", isDirectory: true)
        let name = "SiYe-" + Date().ISO8601Format().replacingOccurrences(of: ":", with: "-")
        let report = directory.appendingPathComponent(name + ".txt")
        try manager.createDirectory(at: directory, withIntermediateDirectories: false)
        do {
            let options: Data.WritingOptions = [.atomic, .completeFileProtection]
            try Data(text.utf8).write(to: report, options: options)
            if let png {
                let image = directory.appendingPathComponent(name + ".png")
                try png.write(to: image, options: options)
                urls = [report, image]
            } else {
                urls = [report]
            }
        } catch {
            try? manager.removeItem(at: directory)
            throw error
        }
    }

    func removeFiles() {
        try? FileManager.default.removeItem(at: directory)
    }

    deinit { removeFiles() }
}

private struct FeedbackShare: UIViewControllerRepresentable {
    let files: FeedbackExport

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: files.urls, applicationActivities: nil)
        controller.completionWithItemsHandler = { [files] _, _, _, _ in files.removeFiles() }
        return controller
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
#endif

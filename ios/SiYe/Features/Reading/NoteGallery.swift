import SwiftUI
import SiYeCore

struct NoteGallery: View {
    @Environment(\.theme) private var theme
    let platform: Platform
    let photos: [URL]
    let showOriginal: () -> Void
    @State private var index = 0
    @State private var expanded = false
    @State private var aspectRatio: CGFloat = 1

    var body: some View {
        theme.surfaceSecondary
            .aspectRatio(aspectRatio, contentMode: .fit)
            .overlay { pages(fullScreen: false) }
            .clipped()
            .overlay(alignment: .topTrailing) { counter }
            .fullScreenCover(isPresented: $expanded) {
                pages(fullScreen: true)
                    .background(Color.black, ignoresSafeAreaEdges: .all)
                    .overlay(alignment: .topLeading) { counter }
                    .overlay(alignment: .topTrailing) {
                        CloseReadingImage { expanded = false }
                    }
            }
    }

    private func pages(fullScreen: Bool) -> some View {
        TabView(selection: $index) {
            ForEach(photos.indices, id: \.self) { position in
                ItemPhoto(url: photos[position], platform: platform, size: .article) { phase in
                    let label = "第 \(position + 1) 张图片"
                    switch phase {
                    case .success(let image):
                        if fullScreen {
                            ZoomableReadingImage(image: image, label: label)
                        } else {
                            Button { expanded = true } label: {
                                image.resizable().scaledToFit()
                                    .onGeometryChange(for: CGFloat.self) { proxy in
                                        proxy.size.width / max(1, proxy.size.height)
                                    } action: { ratio in
                                        // 用首图决定整组的高度，翻页时正文不会跳动。
                                        if position == 0, ratio > 0 {
                                            let measured = min(1.6, max(0.8, ratio))
                                            if abs(measured - aspectRatio) > 0.01 { aspectRatio = measured }
                                        }
                                    }
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("放大\(label)")
                            .accessibilityIdentifier("galleryImage.\(position)")
                        }
                    case .failure:
                        if fullScreen {
                            Label("图片加载失败", systemImage: "photo").foregroundStyle(.white)
                        } else {
                            Button("在原文中查看图片", systemImage: "photo", action: showOriginal)
                                .frame(minHeight: 44)
                        }
                    default: ProgressView()
                    }
                }
                .tag(position)
            }
        }
        .tabViewStyle(.page(indexDisplayMode: .never))
    }

    @ViewBuilder
    private var counter: some View {
        if photos.count > 1 {
            Text("\(index + 1) / \(photos.count)")
                .font(.caption.weight(.semibold).monospacedDigit())
                .foregroundStyle(.white)
                .padding(.vertical, 5)
                .padding(.horizontal, 10)
                .background(.black.opacity(0.55), in: Capsule())
                .padding(14)
                .allowsHitTesting(false)
                .accessibilityLabel("第 \(index + 1) 张，共 \(photos.count) 张")
                .accessibilityIdentifier("galleryIndex.\(index)")
        }
    }
}

struct ZoomableReadingImage: View {
    let image: Image
    let label: String
    @State private var scale: CGFloat = 1
    @GestureState private var magnification: CGFloat = 1

    var body: some View {
        let zoom = min(5, max(1, scale * magnification))
        GeometryReader { geometry in
            ScrollView([.horizontal, .vertical]) {
                image.resizable().scaledToFit()
                    .frame(width: geometry.size.width * zoom, height: geometry.size.height * zoom)
                    .onTapGesture(count: 2) { scale = scale > 1 ? 1 : 2.5 }
                    .accessibilityLabel(label)
            }
            .defaultScrollAnchor(.center)
            .scrollIndicators(.hidden)
            .scrollDisabled(zoom <= 1)
            .simultaneousGesture(
                MagnifyGesture()
                    .updating($magnification) { value, state, _ in state = value.magnification }
                    .onEnded { value in scale = min(5, max(1, scale * value.magnification)) }
            )
        }
    }
}

struct CloseReadingImage: View {
    let close: () -> Void

    var body: some View {
        Button(action: close) {
            Image(systemName: "xmark.circle.fill")
                .font(.title)
                .foregroundStyle(.white, .black.opacity(0.6))
                .frame(width: 48, height: 48)
        }
        .accessibilityLabel("关闭大图")
        .padding(.horizontal)
    }
}

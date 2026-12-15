// 四野图标里的山、河与天空。景色独立于文字，宽度变化时保留右侧地平线。
import SwiftUI

struct Landscape: View {
    @Environment(\.theme) private var theme

    var body: some View {
        let sky = theme.isDark ? Color(hex: 0x203052) : Color(hex: 0xD7E8FF)
        let water = theme.isDark ? Color(hex: 0x203544) : Color(hex: 0xF3F9FF)
        Canvas { context, size in
            let scale = size.height / 156
            guard scale > 0 else { return }
            context.translateBy(x: size.width - 390 * scale, y: 0)
            context.scaleBy(x: scale, y: scale)

            func paint(_ path: Path, _ color: Color) {
                context.fill(path, with: .color(color))
            }
            let light = theme.isDark ? Color(hex: 0xFEEDC9) : Color(hex: 0xFFBB73)
            paint(Path(ellipseIn: CGRect(x: 249, y: 8, width: 90, height: 90)), light.opacity(0.11))
            paint(Path(ellipseIn: CGRect(x: 273, y: 32, width: 42, height: 42)), light)
            if theme.isDark {
                paint(Path(ellipseIn: CGRect(x: 284, y: 26, width: 37, height: 37)), sky)
            }

            var distant = Path()
            distant.move(to: CGPoint(x: 20, y: 121))
            distant.addCurve(to: CGPoint(x: 195, y: 71), control1: CGPoint(x: 98, y: 115), control2: CGPoint(x: 144, y: 68))
            distant.addCurve(to: CGPoint(x: 335, y: 82), control1: CGPoint(x: 257, y: 75), control2: CGPoint(x: 243, y: 101))
            distant.addLine(to: CGPoint(x: 390, y: 83))
            distant.addLine(to: CGPoint(x: 390, y: 159))
            distant.addLine(to: CGPoint(x: 20, y: 159))
            distant.closeSubpath()
            paint(distant, theme.isDark ? Color(hex: 0x354974) : Color(hex: 0xAECDF9))

            var slope = Path()
            slope.move(to: CGPoint(x: 84, y: 131))
            slope.addCurve(to: CGPoint(x: 221, y: 92), control1: CGPoint(x: 152, y: 127), control2: CGPoint(x: 181, y: 101))
            slope.addCurve(to: CGPoint(x: 390, y: 51), control1: CGPoint(x: 311, y: 79), control2: CGPoint(x: 320, y: 40))
            slope.addLine(to: CGPoint(x: 390, y: 160))
            slope.addLine(to: CGPoint(x: 84, y: 160))
            slope.closeSubpath()
            paint(slope, theme.isDark ? Color(hex: 0x206466) : Color(hex: 0x51C9BA))

            var foreground = Path()
            foreground.move(to: CGPoint(x: 165, y: 152))
            foreground.addQuadCurve(to: CGPoint(x: 390, y: 84), control: CGPoint(x: 294, y: 100))
            foreground.addLine(to: CGPoint(x: 390, y: 158))
            foreground.addLine(to: CGPoint(x: 165, y: 158))
            foreground.closeSubpath()
            paint(foreground, theme.isDark ? Color(hex: 0x1D4A55) : Color(hex: 0x2AAEA7))

            var hill = Path()
            hill.move(to: CGPoint(x: -300, y: 125))
            hill.addLine(to: CGPoint(x: 0, y: 116))
            hill.addCurve(to: CGPoint(x: 232, y: 94), control1: CGPoint(x: 114, y: 112), control2: CGPoint(x: 159, y: 63))
            hill.addCurve(to: CGPoint(x: 169, y: 156), control1: CGPoint(x: 317, y: 131), control2: CGPoint(x: 151, y: 115))
            hill.addLine(to: CGPoint(x: -300, y: 160))
            hill.closeSubpath()
            paint(hill, theme.isDark ? Color(hex: 0x324C92) : Color(hex: 0x6387EB))

            var river = Path()
            river.move(to: CGPoint(x: 226, y: 92))
            river.addCurve(to: CGPoint(x: 195, y: 130), control1: CGPoint(x: 314, y: 118), control2: CGPoint(x: 179, y: 105))
            river.addQuadCurve(to: CGPoint(x: 279, y: 156), control: CGPoint(x: 211, y: 146))
            river.addLine(to: CGPoint(x: 121, y: 159))
            river.addCurve(to: CGPoint(x: 226, y: 92), control1: CGPoint(x: 114, y: 105), control2: CGPoint(x: 291, y: 119))
            river.closeSubpath()
            paint(river, water)

            for (x, y, r): (CGFloat, CGFloat, CGFloat) in [(211, 37, 8), (234, 27, 5), (242, 47, 4)] {
                var bird = Path()
                bird.move(to: CGPoint(x: x-r, y: y-2))
                bird.addQuadCurve(to: CGPoint(x: x, y: y+2), control: CGPoint(x: x-2, y: y-2))
                bird.addQuadCurve(to: CGPoint(x: x+r, y: y-3), control: CGPoint(x: x+2, y: y-3))
                context.stroke(bird, with: .color(theme.textSecondary.opacity(0.8)), style: StrokeStyle(lineWidth: 1.4, lineCap: .round))
            }
        }
        .background(LinearGradient(colors: [sky.opacity(0.25), sky, water], startPoint: .top, endPoint: .bottom))
        .mask(LinearGradient(stops: [
            .init(color: .clear, location: 0),
            .init(color: .black, location: 0.34),
            .init(color: .black, location: 1)
        ], startPoint: .leading, endPoint: .trailing))
        .clipped()
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}

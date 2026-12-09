import SwiftUI

struct FlowBackground: View {
    @ObservedObject var history: FocusHistory
    let running: Bool
    let visible: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var elapsed: TimeInterval = 0
    @State private var started: Date?

    var body: some View {
        let palette = FlowPalette(history.selectedCategory)
        Group {
            if visible && running && !reduceMotion {
                TimelineView(.periodic(from: started ?? .now, by: 1.0 / 24)) { tick in
                    let seconds = elapsed + (started.map { max(0, tick.date.timeIntervalSince($0)) } ?? 0)
                    gradient(at: seconds, palette: palette)
                }
            } else {
                gradient(at: reduceMotion ? 0 : elapsed, palette: palette)
            }
        }
        .onChange(of: running, initial: true) { _, active in
            let now = Date()
            if let started { elapsed += now.timeIntervalSince(started) }
            started = active ? now : nil
        }
        .opacity(0.34)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func gradient(at seconds: Double, palette: FlowPalette) -> some View {
        let x = 0.5 + 0.25 * sin(seconds * 0.72) + 0.07 * cos(seconds * 0.13)
        let y = 0.5 + 0.24 * cos(seconds * 0.56) + 0.08 * sin(seconds * 0.19)
        if #available(macOS 15, *) {
            MeshGradient(width: 3, height: 3, points: [
                [0, 0], [Float(y), 0], [1, 0],
                [0, Float(x)], [Float(x), Float(y)], [1, Float(1 - x)],
                [0, 1], [Float(1 - y), 1], [1, 1]
            ], colors: [
                palette.base.opacity(0.25), palette.neighbor, palette.base.opacity(0.7),
                palette.base, palette.base.opacity(0.35), palette.accent,
                palette.neighbor.opacity(0.4), palette.counterpart, palette.base
            ], background: .clear)
        } else {
            Canvas { context, size in
                let radius = max(size.width, size.height) * 0.8
                context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(palette.base.opacity(0.55)))
                let spots = [(CGPoint(x: x, y: 0.1), palette.neighbor),
                             (CGPoint(x: 0.95, y: y), palette.accent),
                             (CGPoint(x: 1 - y, y: 0.95), palette.counterpart)]
                for (point, tint) in spots {
                    let center = CGPoint(x: point.x * size.width, y: point.y * size.height)
                    context.fill(Path(CGRect(origin: .zero, size: size)), with: .radialGradient(
                        Gradient(colors: [tint, tint.opacity(0)]), center: center, startRadius: 0, endRadius: radius
                    ))
                }
            }
        }
    }
}

private struct FlowPalette {
    let base: Color
    let neighbor: Color
    let counterpart: Color
    let accent: Color

    init(_ category: WorkCategory) {
        base = category.color
        let rgb = NSColor(srgbRed: category.red, green: category.green, blue: category.blue, alpha: 1)
        let hue = rgb.hueComponent
        let saturation = rgb.saturationComponent
        let brightness = rgb.brightnessComponent

        func shifted(_ degrees: Double, neutralBrightness: Double) -> Color {
            // У серого нет выраженного оттенка. Различаем его варианты светлотой.
            let neutralWeight = max(0, 1 - saturation / 0.2)
            let value = brightness + (neutralBrightness - brightness) * neutralWeight
            let h = (hue + degrees / 360 + 1).truncatingRemainder(dividingBy: 1)
            return Color(hue: h, saturation: saturation, brightness: value)
        }

        neighbor = shifted(19, neutralBrightness: brightness * 0.55)
        counterpart = shifted(-28, neutralBrightness: brightness * 0.65 + 0.35)
        accent = shifted(-93, neutralBrightness: 0.5)
    }
}

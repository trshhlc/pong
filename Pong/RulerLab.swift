#if DEBUG
import SwiftUI

struct RulerLab: View {
    @State private var timer = 15 * 60 + 30
    @State private var work = 25 * 60
    @State private var rest = 5 * 60

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            sample("Timer", duration: $timer, style: .preview)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
            VStack(spacing: 0) {
                sample("Work", duration: $work, style: .compact)
                Divider().padding(.horizontal, 18)
                sample("Break", duration: $rest, style: .compact)
            }
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
        }
        .padding(24)
        .frame(width: 380)
        .background(Color(NSColor.windowBackgroundColor))
    }

    private func sample(_ title: String, duration: Binding<Int>, style: DurationRulerStyle) -> some View {
        DurationRuler(title: title, duration: duration, style: style) { time, ruler in
            VStack(spacing: style == .compact ? 7 : 14) {
                HStack(alignment: .firstTextBaseline) {
                    Text(title)
                        .font(.system(size: style == .compact ? 13 : 15, weight: .medium, design: .rounded))
                        .foregroundStyle(.secondary)
                    Spacer()
                    time
                }
                ruler
            }
            .padding(style == .compact ? 16 : 18)
        }
    }
}
#endif

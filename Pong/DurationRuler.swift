import AppKit
import SwiftUI

enum DurationRulerStyle {
    case timer, compact, preview

    var scaleHeight: CGFloat {
        switch self {
        case .timer: Metrics.rulerHeight
        case .compact: 27
        case .preview: 57
        }
    }
}

/// У шкалы и цифр единое состояние, но страницы размещают их независимо.
struct DurationRuler<Layout: View>: View {
    private enum Unit: Hashable {
        case hours, minutes, seconds

        var step: Int {
            switch self {
            case .hours: 3_600
            case .minutes: 60
            case .seconds: 1
            }
        }
    }
    let title: String
    let style: DurationRulerStyle
    let range: ClosedRange<Int>
    let readoutColor: Color
    let accent: Color
    /// Главная линейка страницы: при появлении и по focusRequest фокус встаёт на её минуты
    let focusMinutes: Bool
    /// Растёт, когда на странице не осталось фокуса и его надо вернуть
    let focusRequest: Int
    let onFocusChange: (Bool) -> Void
    /// Идёт ли ввод цифр с клавиатуры: пока идёт, Return и Esc достаются линейке
    let onDraftChange: (Bool) -> Void
    let layout: (AnyView, AnyView) -> Layout
    @Binding private var duration: Int
    @State private var scrollUnit: Unit
    @State private var hoveredUnit: Unit?
    @State private var dragStart: Double?
    @State private var dragCenter: Double?
    @State private var dragSelection: Int?
    @State private var scrollRemainder = 0.0
    @State private var draft: String?
    @FocusState private var focusedUnit: Unit?

    init(title: String, duration: Binding<Int>, style: DurationRulerStyle, range: ClosedRange<Int> = TimerModel.durationRange,
         readoutColor: Color = .primary, accent: Color = Theme.accent, focusMinutes: Bool = false,
         focusRequest: Int = 0,
         onFocusChange: @escaping (Bool) -> Void = { _ in },
         onDraftChange: @escaping (Bool) -> Void = { _ in },
         @ViewBuilder layout: @escaping (AnyView, AnyView) -> Layout) {
        self.title = title
        self.style = style
        self.range = range
        self.readoutColor = readoutColor
        self.accent = accent
        self.focusMinutes = focusMinutes
        self.focusRequest = focusRequest
        self.onFocusChange = onFocusChange
        self.onDraftChange = onDraftChange
        self.layout = layout
        _duration = duration
        _scrollUnit = State(initialValue: duration.wrappedValue < 60 ? .seconds : .minutes)
    }

    private var compact: Bool { style == .compact }
    private var zoom: Double { scrollUnit == .seconds ? 1 : 0 }
    private var spacing: Double { RulerScale.spacing(zoom: zoom, style: style) }
    private var scrollStep: Double { Double(scrollUnit.step) }
    private var value: Int { dragSelection ?? duration }

    var body: some View {
        layout(AnyView(readout), AnyView(scale))
            .task {
                if focusMinutes { focusedUnit = .minutes }
            }
            .onChange(of: focusedUnit) { _, field in
                draft = nil
                if let field { selectScrollUnit(field) }
                onFocusChange(field != nil)
            }
            .onChange(of: focusRequest) {
                if focusMinutes, focusedUnit == nil { focusedUnit = .minutes }
            }
            .onChange(of: draft != nil) { _, drafting in onDraftChange(drafting) }
            .onDisappear {
                onFocusChange(false)
                onDraftChange(false)
            }
    }

    private var readout: some View {
        HStack(spacing: 1) {
            if value >= 3_600 {
                digit(.hours, value / 3_600, label: "Hours")
                separator
            }
            digit(.minutes, value / 60 % 60, label: "Minutes")
            separator
            digit(.seconds, value % 60, label: "Seconds")
        }
        .font(.system(size: compact ? 21 : (style == .timer ? (value >= 3_600 ? 44 : 54) : 49),
                      weight: .light, design: .rounded))
        .monospacedDigit()
        .fixedSize()
        .animation(dragCenter == nil ? Motion.snappy : nil, value: duration)
    }

    private var scale: some View {
        RulerScale(center: dragCenter ?? Double(duration), zoom: zoom, style: style, maximum: range.upperBound)
            .frame(height: style.scaleHeight)
            .overlay(alignment: .top) {
                Capsule()
                    .fill(accent)
                    .frame(width: compact ? 3 : 4, height: compact ? 17 : (style == .timer ? 26 : 29))
                    .shadow(color: accent.opacity(0.45), radius: 3)
                    .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
            .gesture(drag)
            .animation(dragCenter == nil ? Motion.snappy : nil, value: duration)
            .background {
                RulerInput(onScroll: scroll, onTab: {
                    if let focusedUnit { commitDraft(for: focusedUnit) }
                })
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(title)
            .accessibilityValue(TimeFormat.clock(value))
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: adjust(by: 1)
                case .decrement: adjust(by: -1)
                @unknown default: break
                }
            }
    }

    private var separator: some View {
        VStack(spacing: compact ? 3 : 6) {
            Circle().frame(width: compact ? 2 : 4, height: compact ? 2 : 4)
            Circle().frame(width: compact ? 2 : 4, height: compact ? 2 : 4)
        }
        .foregroundStyle(Color.primary.opacity(0.48))
        .frame(width: compact ? 7 : (style == .timer ? 9 : 12))
        .accessibilityHidden(true)
    }

    private func digit(_ field: Unit, _ number: Int, label: String) -> some View {
        let focused = field == focusedUnit
        let selected = field == scrollUnit && (style != .timer || focused)
        let editing = focused && draft != nil
        let shown = editing ? (Int(draft ?? "") ?? 0) : number
        let digits = field == .seconds || (field == .minutes && (value >= 3_600 || style != .timer)) ? 2 : 1
        return Text(shown.formatted(.number.precision(.integerLength(digits...)).grouping(.never)))
            .contentTransition(.numericText(value: Double(shown)))
            .modifier(DigitPulse(pulse: style != .timer || focusedUnit != nil || dragCenter != nil ? number : -1))
            .foregroundStyle(selected ? accent : readoutColor)
            .padding(.horizontal, style == .timer ? 1 : (compact ? 3 : 5))
            .padding(.vertical, style == .timer ? 0 : 2)
            .background {
                if selected || hoveredUnit == field {
                    RoundedRectangle(cornerRadius: 7)
                        .fill(selected ? accent.opacity(0.09) : Color.primary.opacity(0.07))
                }
            }
            .pongFocusOutline(focused)
            .overlay(alignment: .bottom) {
                if editing {
                    Capsule().fill(accent).frame(width: compact ? 15 : 24, height: 2)
                }
            }
            .contentShape(Rectangle())
            .onHover { hovering in
                if hovering { hoveredUnit = field }
                else if hoveredUnit == field { hoveredUnit = nil }
            }
            .onTapGesture { selectForScroll(field) }
            .focusable(interactions: .edit)
            .focused($focusedUnit, equals: field)
            .focusEffectDisabled()
            .onKeyPress { handleKey($0, field: field) }
            .accessibilityLabel(label)
            .accessibilityValue(String(shown))
            .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { selectForScroll(field) }
    }

    private func selectForScroll(_ field: Unit) {
        focusedUnit = field
        selectScrollUnit(field)
    }

    private func selectScrollUnit(_ field: Unit) {
        guard scrollUnit != field else { return }
        scrollRemainder = 0
        withAnimation(.easeInOut(duration: 0.30)) { scrollUnit = field }
    }

    private func handleKey(_ press: KeyPress, field: Unit) -> KeyPress.Result {
        guard press.modifiers.intersection([.command, .control, .option]).isEmpty else { return .ignored }
        let step = field.step
        switch press.key {
        case .leftArrow, .downArrow:
            draft = nil
            adjust(to: duration - step)
        case .rightArrow, .upArrow:
            draft = nil
            adjust(to: duration + step)
        case .escape:
            if draft != nil { draft = nil }
            else { focusedUnit = nil }
        case .return:
            commitDraft(for: field)
        case .delete:
            guard let typed = draft else { return .ignored }
            draft = typed.isEmpty ? nil : String(typed.dropLast())
        default:
            if press.characters == "\u{3}" {
                commitDraft(for: field)
                return .handled
            }
            guard press.characters.count == 1, let digit = press.characters.first?.wholeNumberValue,
                  (0...9).contains(digit) else { return .ignored }
            let typed = (draft ?? "") + String(digit)
            if typed.count <= 2, let number = Int(typed) {
                let maximum = inputLimit(for: field)
                draft = number > maximum ? String(maximum) : typed
            }
        }
        return .handled
    }

    private func durationWithout(_ field: Unit) -> Int {
        let unitValue = duration / field.step
        let current = field == .hours ? unitValue : unitValue % 60
        return duration - current * field.step
    }

    private func inputLimit(for field: Unit) -> Int {
        let available = (range.upperBound - durationWithout(field)) / field.step
        return field == .hours ? available : min(59, available)
    }

    private func commitDraft(for field: Unit) {
        defer { draft = nil }
        guard let draft, let number = Int(draft) else { return }
        let next = durationWithout(field) + min(number, inputLimit(for: field)) * field.step
        adjust(to: next)
    }

    private var drag: some Gesture {
        DragGesture(minimumDistance: 2)
            .onChanged { gesture in
                if dragStart == nil { dragStart = Double(duration) }
                let start = dragStart ?? Double(duration)
                let distance = -Double(gesture.translation.width)
                let pointsPerStep = scrollUnit == .hours ? 24 : spacing * scrollStep
                let steps = distance / pointsPerStep
                preview(from: start, steps: steps)
            }
            .onEnded { _ in finishScrub() }
    }

    private func scroll(_ event: NSEvent) {
        guard event.momentumPhase.isEmpty else { return }
        let x = event.scrollingDeltaX
        let y = event.scrollingDeltaY
        let points = -Double(abs(x) >= abs(y) ? x : y)
        guard event.hasPreciseScrollingDeltas, !event.phase.isEmpty else {
            if points != 0 { adjust(by: points > 0 ? 1 : -1) }
            return
        }

        if event.phase.contains(.began) || dragStart == nil {
            dragStart = Double(duration)
            scrollRemainder = 0
        }
        if event.phase.contains(.began) || event.phase.contains(.changed) {
            let pointsPerStep = scrollUnit == .hours ? 24 : spacing * scrollStep
            scrollRemainder += points / pointsPerStep
            if let dragStart { preview(from: dragStart, steps: scrollRemainder) }
        }
        if event.phase.contains(.ended) || event.phase.contains(.cancelled) { finishScrub() }
    }

    private func adjust(by steps: Double) {
        adjust(to: duration + Int(steps * scrollStep))
    }

    private func preview(from start: Double, steps: Double) {
        dragCenter = (start + steps * scrollStep).clamped(to: Double(range.lowerBound)...Double(range.upperBound))
        let next = Int((start + steps.rounded() * scrollStep).rounded()).clamped(to: range)
        if next != value { Haptics.tick() }
        dragSelection = next
    }

    private func finishScrub() {
        let next = dragSelection
        dragStart = nil
        scrollRemainder = 0
        withAnimation(Motion.snappy) {
            dragCenter = nil
            dragSelection = nil
            if let next { adjust(to: next, feedback: false) }
        }
    }

    private func adjust(to proposed: Int, feedback: Bool = true) {
        let next = proposed.clamped(to: range)
        guard next != duration else { return }
        if feedback { Haptics.tick() }
        withAnimation(Motion.snappy) {
            duration = next
            if next < 3_600 {
                if scrollUnit == .hours { scrollUnit = .minutes }
                if focusedUnit == .hours { focusedUnit = .minutes }
            }
        }
    }
}

private struct DigitPulse: ViewModifier {
    let pulse: Int

    func body(content: Content) -> some View {
        content.keyframeAnimator(initialValue: 1.0, trigger: pulse) { digit, opacity in
            digit.opacity(opacity)
        } keyframes: { _ in
            LinearKeyframe(0.48, duration: 0.07)
            LinearKeyframe(1, duration: 0.16)
        }
    }
}

/// Обе шкалы используют секунды. Меняется только расстояние между рисками.
private struct RulerScale: View, Animatable {
    @Environment(\.displayScale) private var displayScale
    var center: Double
    var zoom: Double
    let style: DurationRulerStyle
    let maximum: Int
    private var compact: Bool { style == .compact }

    var animatableData: AnimatablePair<Double, Double> {
        get { AnimatablePair(center, zoom) }
        set { (center, zoom) = (newValue.first, newValue.second) }
    }

    static func spacing(zoom: Double, style: DurationRulerStyle) -> Double {
        let coarse = (style == .timer ? 9.0 : (style == .compact ? 10.0 : 13.0)) / 60
        let fine = style == .compact ? 4.0 : 5.2
        return coarse * pow(fine / coarse, zoom.clamped(to: 0...1))
    }

    var body: some View {
        Canvas { context, size in
            let scale = Self.spacing(zoom: zoom, style: style)
            let fine = min(1, max(0, zoom))
            // Секундные риски постепенно исчезают, когда между ними остаётся меньше двух точек.
            let detail = fine * (scale - 1).clamped(to: 0...1)
            let radius = size.width / 2 / scale
            let first = max(0, Int((center - radius).rounded(.down)))
            let last = min(maximum, Int((center + radius).rounded(.up)))
            guard first <= last else { return }
            for second in first...last {
                let minute = second % 60 == 0
                let major = second % 300 == 0
                if !minute && detail == 0 { continue }

                let x = size.width / 2 + (Double(second) - center) * scale
                let tickWidth: CGFloat = major ? 2 : (minute ? 1.5 : 0.9)
                let tall = minute || second % 10 == 0
                let tickHeight: CGFloat = tall ? (compact ? 13 : 21) : (compact ? 6 : 9)
                let height = minute && !major ? tickHeight * (0.57 + fine * 0.30) : tickHeight
                let opacity = minute ? (major ? 0.82 : 0.46 + fine * 0.25) : detail * (tall ? 0.46 : 0.25)
                let left = x - tickWidth / 2
                let alignedLeft = minute ? (left * displayScale).rounded() / displayScale : left
                let tick = CGRect(x: alignedLeft, y: 3, width: tickWidth, height: height)
                context.fill(Path(roundedRect: tick, cornerRadius: major ? 0.5 : tickWidth / 2),
                             with: .color(.primary.opacity(opacity)))

                let labelOpacity = major ? 1 : (minute ? fine : detail)
                if labelOpacity > 0 && second % 10 == 0 {
                    let label = minute ? "\(second / 60)" : ":\(second % 60)"
                    let text = Text(label)
                        .font(.system(size: compact ? 9 : 11, weight: .medium, design: .rounded))
                        .foregroundStyle(Color.secondary.opacity(labelOpacity))
                    context.draw(text, at: CGPoint(x: x, y: size.height - 7))
                }
            }
        }
        .mask {
            LinearGradient(stops: [
                .init(color: .clear, location: 0), .init(color: .black, location: 0.2),
                .init(color: .black, location: 0.8), .init(color: .clear, location: 1),
            ], startPoint: .leading, endPoint: .trailing)
        }
    }
}

private struct RulerInput: NSViewRepresentable {
    var onScroll: (NSEvent) -> Void
    var onTab: () -> Void

    func makeNSView(context: Context) -> InputRegion { InputRegion() }

    func updateNSView(_ view: InputRegion, context: Context) {
        view.onScroll = onScroll
        view.onTab = onTab
    }

    static func dismantleNSView(_ view: InputRegion, coordinator: Void) {
        view.removeMonitor()
    }

    final class InputRegion: NSView {
        var onScroll: ((NSEvent) -> Void)?
        var onTab: (() -> Void)?
        private var monitor: Any?
        private var trackingScroll = false

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            removeMonitor()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .keyDown]) { [weak self] event in
                guard let self, let window, event.window === window else { return event }
                if event.type == .keyDown {
                    if event.keyCode == 48,
                       event.modifierFlags.intersection([.control, .option, .command]).isEmpty {
                        onTab?()
                    }
                    return event
                }
                let inside = bounds.contains(convert(event.locationInWindow, from: nil))
                if event.hasPreciseScrollingDeltas && !event.phase.isEmpty {
                    if event.phase.contains(.began) { trackingScroll = inside }
                    guard trackingScroll else { return event }
                    if event.phase.contains(.ended) || event.phase.contains(.cancelled) {
                        trackingScroll = false
                    }
                } else if !inside {
                    return event
                }
                onScroll?(event)
                return nil
            }
        }

        func removeMonitor() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            trackingScroll = false
        }
    }
}

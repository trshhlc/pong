//
//  PopupView.swift
//  Pong
//
//  Содержимое окна: страница таймера и страница помодоро.
//  Страницы сменяют друг друга сдвигом вбок.
//
//  Раскладка таймера: линейка сверху, под ней второстепенные кнопки,
//  внизу слева главная кнопка, справа крупные тонкие цифры.
//  Кнопки — просто слова без подложки.
//

import SwiftUI

struct PopupView: View {
    @ObservedObject var model: TimerModel
    @ObservedObject var presence: PopupPresence
    let actions: PopupActions

    private let leadingPage = AnyTransition.move(edge: .leading).combined(with: .opacity)
    private let trailingPage = AnyTransition.move(edge: .trailing).combined(with: .opacity)

    var body: some View {
        ZStack {
            if presence.page == .pomodoro || presence.page == .history {
                pomodoroPages
                    .transition(trailingPage)
            } else {
                timerPages
                    .transition(leadingPage)
            }
        }
        .id(presence.presentation)
        .frame(width: presence.contentSize.width, height: presence.contentSize.height)
        .background {
            if model.isFlow {
                FlowBackground(history: model.history, running: model.state == .running,
                               visible: presence.isVisible && presence.page == .timer)
                    .opacity(presence.page == .timer ? 1 : 0)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: Metrics.popupCorner, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: Metrics.popupCorner, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        }
    }

    private var pomodoroPages: some View {
        ZStack {
            if presence.page == .history {
                FocusPage(title: "history", back: actions.backFromFocusPage) {
                    FocusHistoryList(history: model.history, showsTitle: false)
                }
                .transition(trailingPage)
            } else {
                PomodoroPage(model: model, settings: model.pomodoro, history: model.history,
                             presence: presence, actions: actions)
                    .buttonStyle(PongButtonStyle())
                    .transition(leadingPage)
            }
        }
    }

    private var timerPages: some View {
        ZStack {
            switch presence.page {
            case .categories:
                FocusPage(title: "categories", back: actions.backFromFocusPage) {
                    ScrollView {
                        WorkCategoryEditor(history: model.history, select: model.selectCategory,
                                           archive: model.archiveCategory, didEdit: model.refreshCategoryColor)
                    }
                    .scrollIndicators(.hidden)
                }
                .transition(trailingPage)
            case .cycle(let phaseID):
                FocusPage(title: "pomodoro", back: actions.backFromFocusPage) {
                    ScrollView {
                        FocusPhaseEditor(history: model.history, phaseID: phaseID, close: actions.backFromFocusPage)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .transition(trailingPage)
            default:
                TimerPage(model: model, history: model.history, presence: presence, actions: actions)
                    .buttonStyle(PongButtonStyle())
                    .transition(leadingPage)
            }
        }
    }
}

// MARK: - Таймер

struct TimerPage: View {
    @ObservedObject var model: TimerModel
    @ObservedObject var history: FocusHistory
    @ObservedObject var presence: PopupPresence
    let actions: PopupActions

    private var duration: Binding<Int> {
        Binding(get: { model.editableDuration }, set: { model.setDuration($0) })
    }

    private var primaryTitle: String {
        switch model.state {
        case .idle: "start"
        case .running: "pause"
        case .paused: "resume"
        }
    }

    var body: some View {
        DurationRuler(title: "Timer", duration: duration, style: .timer,
                      readoutColor: model.state == .paused ? .secondary : .primary,
                      accent: model.isOnBreak ? .secondary : history.selectedCategory.color,
                      focusMinutes: true, focusRequest: presence.focusRequest,
                      onFocusChange: { presence.setFocus(.timer, active: $0) },
                      onDraftChange: { presence.setDrafting($0) }) { time, ruler in
            VStack(spacing: 0) {
                if !model.isFlow { ruler }

                HStack {
                    // Отменить можно сразу, даже пока мяч ещё улетает с ракетки
                    if model.isActive {
                        Button("finish", action: actions.cancel)
                    } else {
                        Button("pomodoro", action: actions.startPomodoro)
                    }
                    Spacer()
                    Button(action: actions.openPomodoro) {
                        HStack(spacing: 4) {
                            Text("settings")
                            Image(systemName: "chevron.right").imageScale(.small).accessibilityHidden(true)
                        }
                    }
                }
                .overlay {
                    // На перерыве выбор относится к следующей помидорке: прошлая уже записана
                    WorkCategoryMenu(history: history,
                                     select: model.selectCategory, manage: actions.categories)
                }
                .padding(.top, 10)

                Spacer(minLength: 0)

                if model.mode == .pomodoro && model.isActive {
                    HStack(spacing: 14) {
                        if model.canExtend { Button("+5 min", action: model.extendFiveMinutes) }
                        if model.canExtend && !model.isOnBreak {
                            Button("flow", action: model.enterFlow)
                        }
                        if model.canFinishWork {
                            Button(model.cycleLimit == model.cycle ? "finish cycle" : "take a break", action: model.finishWork)
                        }
                        Spacer()
                    }
                }

                HStack(alignment: .lastTextBaseline, spacing: 8) {
                    VStack(alignment: .leading, spacing: 6) {
                        if model.mode == .pomodoro && model.isActive {
                            CycleDots(model: model, history: history, open: actions.cycle)
                                .transition(.opacity)
                        }
                        status
                        Button(primaryTitle, action: actions.primary)
                    }
                    Spacer()
                    if model.isFlow { Text("∞").font(.system(size: 54, weight: .light)) } else { time }
                }
            }
            .padding(Metrics.popupPadding)
        }
        // Во flow цифр нет, и фокус пропадает. Когда цифры вернулись, возвращаем и фокус
        .onChange(of: model.isFlow) { _, flow in
            if !flow { Task { @MainActor in presence.requestDurationFocus() } }
        }
    }

    /// Фаза и во сколько закончится. Пока таймер стоит, пересчитывается раз в минуту
    private var status: some View {
        TimelineView(.everyMinute) { context in
            Text(statusText(now: context.date))
                .font(.system(size: 12, weight: .medium, design: .rounded))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
    }

    private func statusText(now: Date) -> String {
        if model.state == .paused { return "paused" }

        if model.isFlow { return "flow" }
        let end = model.isActive
            ? (model.endDate ?? now)
            : now.addingTimeInterval(TimeInterval(model.editableDuration))
        let until = "ends at \(end.formatted(date: .omitted, time: .shortened))"

        guard model.mode == .pomodoro && model.isActive else { return until }
        return (model.phase == .work ? "work · " : "break · ") + until
    }
}

struct CycleDots: View {
    @ObservedObject var model: TimerModel
    @ObservedObject var history: FocusHistory
    let open: (UUID) -> Void

    var body: some View {
        let last = max(model.cycleLimit ?? model.cycle, model.cycle)
        let first = max(1, last - 11)
        HStack(spacing: 2) {
            if first > 1 { Text("+\(first - 1)").font(.caption2.monospacedDigit()) }
            ForEach(first...last, id: \.self) { index in
                if (index != model.cycle || model.isOnBreak), let phase = model.completedPhases.first(where: { $0.cycle == index }) {
                    Button { open(phase.id) } label: {
                        FocusCycleDot(segments: phase.segments, categories: history.allCategories, compact: true)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(verbatim: "Cycle \(index)"))
                } else if index == model.cycle, !model.isOnBreak {
                    let segments = model.currentSegments
                    FocusCycleDot(segments: segments.isEmpty ? [.init(categoryID: history.selection, seconds: 1)] : segments,
                                  categories: history.allCategories, current: true, compact: true)
                } else {
                    FocusCycleDot(segments: [], categories: history.allCategories, compact: true)
                }
            }
        }
    }
}

// MARK: - Помодоро

struct PomodoroPage: View {
    @ObservedObject var model: TimerModel
    @ObservedObject var settings: PomodoroSettings
    @ObservedObject var history: FocusHistory
    @ObservedObject var presence: PopupPresence
    let actions: PopupActions

    private var startTitle: String {
        model.mode == .pomodoro && model.isActive ? "restart" : "start"
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button(action: actions.back) {
                    Label("back", systemImage: "chevron.left")
                }
                Spacer()
                Button(action: actions.history) {
                    HStack(spacing: 4) {
                        Text("history")
                        Image(systemName: "chevron.right").imageScale(.small).accessibilityHidden(true)
                    }
                }
            }

            Spacer(minLength: 0)

            VStack(spacing: 3) {
                SettingRow(title: "cycles", value: $settings.cycles, range: PomodoroSettings.cyclesRange)
                Divider()
                phaseRuler("work", duration: $settings.workSeconds, range: PomodoroSettings.workRange, editor: .work)
                Divider()
                phaseRuler("break", duration: $settings.restSeconds, range: PomodoroSettings.restRange, editor: .rest)
            }

            Spacer(minLength: 0)

            HStack(alignment: .firstTextBaseline) {
                Text(settings.cycles == 0 ? "unlimited cycles" : "total \(TimeFormat.duration(seconds: settings.totalSeconds))")
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .foregroundStyle(.secondary)
                    .contentTransition(.numericText(value: Double(settings.totalSeconds)))
                    .animation(Motion.snappy, value: settings.totalSeconds)
                Spacer()
                Button(startTitle, action: actions.startPomodoro)
            }
        }
        .padding(Metrics.popupPadding)
    }

    private func phaseRuler(_ title: String, duration: Binding<Int>, range: ClosedRange<Int>,
                            editor: PopupPresence.DurationEditor) -> some View {
        DurationRuler(title: title, duration: duration, style: .compact, range: range,
                      accent: editor == .rest ? .secondary : history.category(history.selection).color,
                      focusMinutes: editor == .work, focusRequest: presence.focusRequest,
                      onFocusChange: { presence.setFocus(editor, active: $0) },
                      onDraftChange: { presence.setDrafting($0) }) { time, ruler in
            VStack(spacing: 0) {
                HStack(alignment: .firstTextBaseline) {
                    Text(title)
                        .font(.system(size: 14, weight: .medium, design: .rounded))
                    Spacer()
                    time
                }
                ruler
            }
        }
    }
}

/// Строка настройки: название, минус, число, плюс. Кнопки повторяют нажатие, если их держать
struct SettingRow: View {
    let title: String
    @Binding var value: Int
    let range: ClosedRange<Int>

    var body: some View {
        HStack(spacing: 6) {
            Text(title)
                .font(.system(size: 14, weight: .medium, design: .rounded))
            Spacer()
            stepButton("minus", delta: -1)
            Text(value == 0 ? "∞" : "\(value)")
                .font(.system(size: 17, weight: .light, design: .rounded))
                .monospacedDigit()
                .contentTransition(.numericText(value: Double(value)))
                .frame(width: 58)
            stepButton("plus", delta: 1)
        }
        .frame(height: 30)
        .animation(Motion.snappy, value: value)
    }

    private func stepButton(_ icon: String, delta: Int) -> some View {
        Button {
            value = (value + delta).clamped(to: range)
        } label: {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .semibold))
                .frame(width: 24, height: 24)
        }
        .buttonRepeatBehavior(.enabled)
        .disabled(delta < 0 ? value <= range.lowerBound : value >= range.upperBound)
    }
}

// MARK: - Кнопки

/// Кнопка-слово без подложки. Наведение приглушает, нажатие приглушает сильнее и чуть сжимает
struct PongButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        PongButtonBody(configuration: configuration)
    }
}

private struct PongButtonBody: View {
    let configuration: ButtonStyleConfiguration
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    private var opacity: Double {
        if !isEnabled { return 0.3 }
        if configuration.isPressed { return 0.45 }
        return hovering ? 0.7 : 1
    }

    var body: some View {
        configuration.label
            .font(.system(size: 14, weight: .medium, design: .rounded))
            .foregroundStyle(Color.primary)
            .contentShape(Rectangle())
            .opacity(opacity)
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .onHover { hovering = $0 }
            .animation(Motion.snappy, value: configuration.isPressed)
            .animation(.easeOut(duration: 0.15), value: hovering)
    }
}

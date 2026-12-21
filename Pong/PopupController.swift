//
//  PopupController.swift
//  Pong
//
//  Окно таймера под кнопкой в трее. Своя панель вместо NSPopover: без стрелки,
//  со своей анимацией появления и с клавишами.
//
//  Клавиши: пробел или Return — старт/пауза, ←/→ — минута туда-сюда, Esc — закрыть.
//  Свайп по трекпаду или колесо мыши крутят линейку.
//

import AppKit
import SwiftUI

@MainActor
final class PopupController: NSObject {
    let presence = PopupPresence()
    private let model: TimerModel
    private let panel: PopupPanel
    private let host = NSHostingView<PopupView?>(rootView: nil)
    private var root: PopupView?
    private weak var anchor: NSStatusBarButton?
    private var monitors: [Any] = []
    private(set) var isOpen = false
    init(model: TimerModel) {
        self.model = model
        panel = PopupPanel(size: Metrics.popupSize)
        super.init()

        let actions = PopupActions(
            primary: { [weak self] in self?.primaryAction() },
            cancel: { [weak self] in self?.cancelAction() },
            openPomodoro: { [weak self] in self?.showPage(.pomodoro) },
            back: { [weak self] in self?.showPage(.timer) },
            startPomodoro: { [weak self] in self?.startPomodoro() },
            history: { [weak self] in self?.showPage(.history) },
            cycle: { [weak self] in self?.showPage(.cycle($0)) },
            categories: { [weak self] in self?.showPage(.categories) },
            backFromFocusPage: { [weak self] in self?.backFromFocusPage() }
        )
        root = PopupView(model: model, presence: presence, actions: actions)

        // Размытый фон как у системных поповеров, углы скругляет маска.
        // Тень окна macOS строит по прозрачности, поэтому она тоже скруглённая
        let background = NSVisualEffectView(frame: NSRect(origin: .zero, size: Metrics.popupSize))
        background.material = .popover
        background.blendingMode = .behindWindow
        background.state = .active
        background.maskImage = .roundedMask(radius: Metrics.popupCorner)

        host.sizingOptions = []
        host.frame = background.bounds
        host.autoresizingMask = [.width, .height]
        background.addSubview(host)
        panel.contentView = background
    }

    // MARK: - Показ и скрытие

    func toggle(from button: NSStatusBarButton) {
        isOpen ? close() : show(from: button)
    }

    private func backFromFocusPage() {
        showPage(presence.page == .history ? .pomodoro : .timer)
    }

    private func show(from button: NSStatusBarButton) {
        guard !isOpen else { return }
        isOpen = true
        anchor = button
        let frame = targetFrame(below: button)
        presence.beginPresentation(size: frame.size)
        host.rootView = root

        // Окно выезжает на 6 точек сверху вниз и проявляется
        panel.setFrame(frame.offsetBy(dx: 0, dy: 6), display: false)
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        panel.makeKey()

        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.22
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.25, 1)
            panel.animator().setFrame(frame, display: true)
            panel.animator().alphaValue = 1
        }

        button.highlight(true)
        installMonitors()
    }

    func close() {
        guard isOpen else { return }
        isOpen = false
        presence.isVisible = false
        removeMonitors()
        anchor?.highlight(false)

        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.14
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                // Если за это время окно открыли снова, не прячем его
                guard let self, !self.isOpen else { return }
                self.panel.orderOut(nil)
                self.host.rootView = nil
            }
        })
    }

    /// Под кнопкой по центру, но не за краем экрана
    private func targetFrame(below button: NSStatusBarButton) -> NSRect {
        var size = Metrics.popupSize
        guard let window = button.window else { return NSRect(origin: .zero, size: size) }

        let anchorRect = window.convertToScreen(button.convert(button.bounds, to: nil))
        let top = anchorRect.minY - 6
        if let visible = (window.screen ?? NSScreen.main)?.visibleFrame {
            size.width = min(size.width, max(1, visible.width - 12))
            size.height = min(size.height, max(1, top - visible.minY - 6))
            let x = min(max(anchorRect.midX - size.width / 2, visible.minX + 6), visible.maxX - size.width - 6)
            return NSRect(x: x, y: top - size.height, width: size.width, height: size.height)
        }
        return NSRect(x: anchorRect.midX - size.width / 2, y: top - size.height,
                      width: size.width, height: size.height)
    }

    // MARK: - Действия

    private func primaryAction() {
        Haptics.tap()
        switch model.state {
        case .idle:
            model.startTimer()
            // Закрываем окно, чтобы было видно подачу мяча и как раскрывается капсула
            close()
        case .running:
            withAnimation(Motion.snappy) { model.pause() }
        case .paused:
            withAnimation(Motion.snappy) { model.resume() }
        }
    }

    private func cancelAction() {
        Haptics.tap()
        withAnimation(Motion.spring) { model.cancel() }
    }

    private func startPomodoro() {
        Haptics.tap()
        model.startPomodoro()
        close()
    }

    private func showPage(_ page: PopupPresence.Page) {
        guard presence.page != page, isOpen else { return }
        if presence.page == .categories { panel.makeFirstResponder(nil) }
        withAnimation(Motion.spring) { presence.page = page }
    }

    // MARK: - События

    private func installMonitors() {
        removeMonitors()

        // Клики в строке меню обрабатывает AppKit. Мониторы закрывают окно при кликах вне неё.
        if let global = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { [weak self] event in
            MainActor.assumeIsolated {
                self?.dismissOnOutsidePress(event)
            }
        }) {
            monitors.append(global)
        }

        if let local = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown], handler: { [weak self] event in
            let consumed = MainActor.assumeIsolated { self?.handleLocal(event) ?? false }
            return consumed ? nil : event
        }) {
            monitors.append(local)
        }
    }

    private func removeMonitors() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors.removeAll()
    }

    /// true — событие обработано и дальше не идёт
    private func handleLocal(_ event: NSEvent) -> Bool {
        switch event.type {
        case .leftMouseDown, .rightMouseDown:
            dismissOnOutsidePress(event)
            return false

        case .keyDown:
            guard event.window === panel else { return false }
            return handleKey(event)

        default:
            return false
        }
    }

    private func dismissOnOutsidePress(_ event: NSEvent) {
        var window = event.window
        while let candidate = window {
            if candidate === panel { return }
            window = candidate.parent
        }
        if let eventWindow = event.window, eventWindow === anchor?.window { return }

        let location = event.window?.convertPoint(toScreen: event.locationInWindow)
            ?? event.locationInWindow
        let isInMenuBar = NSScreen.screens.contains { screen in
            let lowerEdge = min(screen.visibleFrame.maxY, screen.frame.maxY - NSStatusBar.system.thickness)
            return location.x >= screen.frame.minX && location.x < screen.frame.maxX
                && location.y >= lowerEdge && location.y <= screen.frame.maxY
        }
        if !isInMenuBar { close() }
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        let escape: UInt16 = 53, space: UInt16 = 49, enter: UInt16 = 36, keypadEnter: UInt16 = 76
        let left: UInt16 = 123, right: UInt16 = 124, down: UInt16 = 125, up: UInt16 = 126
        let key = event.keyCode
        guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return false }
        // Цифры в фокусе всегда, поэтому пробел, Return и Esc работают как кнопки окна.
        // Пока набирают число, Return и Esc достаются линейке: подтвердить или отменить ввод
        let windowKey = key == space || (!presence.isDrafting && [escape, enter, keypadEnter].contains(key))
        if presence.hasDurationFocus && !windowKey { return false }

        switch presence.page {
        case .timer:
            switch key {
            case escape: close()
            case space, enter, keypadEnter: primaryAction()
            case left, down: stepTimer(by: -1)
            case right, up: stepTimer(by: 1)
            default: return false
            }
        case .pomodoro:
            switch key {
            case escape: showPage(.timer)
            case space, enter, keypadEnter: startPomodoro()
            default: return false
            }
        case .history, .categories, .cycle:
            guard key == escape else { return false }
            backFromFocusPage()
        }
        return true
    }

    private func stepTimer(by direction: Int) {
        let time = model.editableDuration
        let step = time < 60 ? 1 : 60
        let next = (time + direction * step).clamped(to: TimerModel.durationRange)
        guard time != next else { return }
        Haptics.tick()
        withAnimation(Motion.snappy) { model.setDuration(next) }
    }
}

/// Какая страница открыта в окне
@MainActor
final class PopupPresence: ObservableObject {
    enum Page: Equatable {
        case timer, pomodoro, history, categories
        case cycle(UUID)

    }
    enum DurationEditor { case timer, work, rest }
    @Published var isVisible = false
    @Published var page: Page = .timer
    /// Растёт, когда фокус пропал с цифр: главная линейка страницы забирает его на минуты
    @Published private(set) var focusRequest = 0
    private(set) var isDrafting = false
    @Published var contentSize = Metrics.popupSize
    @Published private(set) var presentation = 0
    private var focusedEditors: Set<DurationEditor> = []

    var hasDurationFocus: Bool {
        switch page {
        case .timer: focusedEditors.contains(.timer)
        case .pomodoro: focusedEditors.contains(.work) || focusedEditors.contains(.rest)
        case .history, .categories, .cycle: false
        }
    }

    /// На странице с линейками фокус всегда на минутах или секундах. Если он ушёл в никуда,
    /// возвращаем его на минуты главной линейки. Проверяем на следующем ходу: при переходе
    /// с одной линейки на другую сначала приходит потеря фокуса, а потом его получение
    func setFocus(_ editor: DurationEditor, active: Bool) {
        if active {
            focusedEditors.insert(editor)
            return
        }
        guard focusedEditors.remove(editor) != nil else { return }
        Task { @MainActor [weak self] in
            guard let self, self.isVisible, !self.hasDurationFocus else { return }
            self.requestDurationFocus()
        }
    }

    func requestDurationFocus() {
        focusRequest += 1
    }

    func setDrafting(_ drafting: Bool) {
        isDrafting = drafting
    }

    func beginPresentation(size: NSSize) {
        isVisible = true
        focusedEditors.removeAll()
        isDrafting = false
        page = .timer
        contentSize = size
        presentation += 1
    }
}

/// Кнопки окна зовут контроллер через эти замыкания
struct PopupActions {
    var primary: @MainActor () -> Void
    var cancel: @MainActor () -> Void
    var openPomodoro: @MainActor () -> Void
    var back: @MainActor () -> Void
    var startPomodoro: @MainActor () -> Void
    var history: @MainActor () -> Void
    var cycle: @MainActor (UUID) -> Void
    var categories: @MainActor () -> Void
    var backFromFocusPage: @MainActor () -> Void
}

/// Панель без рамки, которая не активирует приложение, но принимает клавиши
final class PopupPanel: NSPanel {
    private let acceptsKeyboard: Bool

    init(size: NSSize, acceptsKeyboard: Bool = true) {
        self.acceptsKeyboard = acceptsKeyboard
        super.init(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        isFloatingPanel = true
        level = .popUpMenu
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
    }

    override var canBecomeKey: Bool { acceptsKeyboard }
    override var canBecomeMain: Bool { false }
}

//
//  StatusItemController.swift
//  Pong
//
//  Кнопка в трее: левый клик открывает окно таймера, правый — меню.
//
//  Ширину кнопки ведёт своя пружина по кадрам экрана (CADisplayLink).
//  NSStatusItem не умеет анимировать длину сам: если просто присвоить новую,
//  строка меню прыгнет. Поэтому каждый кадр двигаем длину на шаг пружины.
//

import AppKit
import SwiftUI
import Combine
import ServiceManagement

@MainActor
final class StatusItemController: NSObject {
    private let model: TimerModel
    private let popup: PopupController
    private let countdown = CountdownOverlay()
    private let tray = TrayState()
    private let statusItem: NSStatusItem
    private let menu = NSMenu()
    private let loginItem = NSMenuItem(title: "Launch at Login", action: nil, keyEquivalent: "")

    private weak var icon: MenuBarIconContainer?
    private var width = SpringValue(Metrics.idleWidth)
    private var displayLink: CADisplayLink?
    private var lastFrame: CFTimeInterval = 0
    private var cancellables = Set<AnyCancellable>()

    init(model: TimerModel, popup: PopupController) {
        self.model = model
        self.popup = popup
        statusItem = NSStatusBar.system.statusItem(withLength: Metrics.idleWidth)
        super.init()

        setUpButton()
        setUpMenu()

        // Ширина зависит от состояния и длины текста времени.
        // Пока идёт подача, трей остаётся квадратом, хотя время уже идёт
        model.$state
            .combineLatest(model.$remaining, model.$isServing)
            .sink { [weak self] state, remaining, serving in
                self?.updateWidth(active: state != .idle && !serving, remaining: remaining)
                self?.updateCountdown(state: state, remaining: remaining)
            }
            .store(in: &cancellables)

        model.history.objectWillChange
            .sink { [weak self] in
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.updateCountdown(state: self.model.state, remaining: self.model.remaining)
                }
            }
            .store(in: &cancellables)
    }

    private func setUpButton() {
        guard let button = statusItem.button else { return }

        let host = NSHostingView(rootView: StatusItemView(model: model, history: model.history, tray: tray))
        host.frame = NSRect(x: 0, y: 0, width: statusItem.length, height: NSStatusBar.system.thickness)
        // Как в paw: обычное aqua/darkAqua убирает серый оттенок .primary в строке меню.
        let icon = MenuBarIconContainer(content: host)
        button.addSubview(icon)
        // AppKit может выделить место в строке меню до того, как кнопка получит размер.
        // Задаём размер иконки явно, чтобы она поместилась и в системный снимок кнопки.
        button.frame = icon.frame
        self.icon = icon

        button.target = self
        button.action = #selector(handleClick(_:))
        button.sendAction(on: [.leftMouseDown, .rightMouseUp])
        button.setAccessibilityLabel("Pong")
    }

    private func setUpMenu() {
        loginItem.target = self
        loginItem.action = #selector(toggleLaunchAtLogin(_:))
        menu.addItem(loginItem)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: ""))
    }

    // MARK: - Клики

    @objc private func handleClick(_ sender: NSStatusBarButton) {
        countdown.hide()
        let event = NSApp.currentEvent
        let isRight = event?.type == .rightMouseUp
            || (event?.type == .leftMouseDown && event?.modifierFlags.contains(.control) == true)

        if isRight {
            popup.close()
            loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
            statusItem.menu = menu
            sender.performClick(nil)
            statusItem.menu = nil
        } else {
            tray.clicks += 1
            popup.toggle(from: sender)
        }
    }

    func finishCountdown() {
        countdown.finish()
    }

    private func updateCountdown(state: TimerModel.State, remaining: Int) {
        // Ноль обрабатывается событием завершения отсчёта. Отмена таймера тоже выставляет 0.
        if model.isFlow { countdown.hide(); return }
        if state == .running && remaining == 0 { return }
        if state == .running, (1...3).contains(remaining), !popup.isOpen,
           let button = statusItem.button {
            let resting = model.mode == .pomodoro && model.phase == .rest
            let color = model.history.category(model.history.selection).color
            countdown.show(remaining, below: button, color: resting ? .labelColor : NSColor(color),
                           extend: model.canExtend ? { [weak model] in model?.extendFiveMinutes() } : nil,
                           flow: model.canExtend && !resting ? { [weak model] in model?.enterFlow() } : nil)
        } else {
            countdown.hide(keepZero: true)
        }
    }

    @objc private func toggleLaunchAtLogin(_ sender: NSMenuItem) {
        let service = SMAppService.mainApp
        do {
            if service.status == .enabled {
                try service.unregister()
            } else {
                try service.register()
            }
        } catch {
            print("Автозапуск: \(error)")
        }
        // macOS может попросить подтвердить автозапуск в настройках
        if service.status == .requiresApproval {
            SMAppService.openSystemSettingsLoginItems()
        }
    }

    // MARK: - Пружина ширины

    private func updateWidth(active: Bool, remaining: Int) {
        let target = active
            ? Metrics.capsuleWidth(for: model.isFlow ? "∞" : TimeFormat.clock(remaining))
            : Metrics.idleWidth
        guard target != width.target else { return }
        width.target = target
        startDisplayLink()
    }

    private func startDisplayLink() {
        guard displayLink == nil, let button = statusItem.button else { return }
        let link = button.displayLink(target: self, selector: #selector(step(_:)))
        link.add(to: .main, forMode: .common)
        lastFrame = 0
        displayLink = link
    }

    @objc private func step(_ link: CADisplayLink) {
        let now = link.timestamp
        // Первый кадр и кадры после долгой паузы считаем обычными, чтобы пружина не «выстрелила»
        let dt = lastFrame == 0 ? 1.0 / 60 : min(now - lastFrame, 1.0 / 30)
        lastFrame = now

        width.step(dt)
        if width.isSettled {
            width.settle()
            setStatusItemLength(width.target)
            link.invalidate()
            displayLink = nil
        } else {
            // Целые точки: дробная ширина размывает текст в трее
            setStatusItemLength(width.value.rounded())
        }
    }

    private func setStatusItemLength(_ length: CGFloat) {
        guard statusItem.length != length else { return }
        statusItem.length = length
        icon?.frame.size.width = length
    }
}

/// Затухающая пружина, та же физика, что у SwiftUI .spring(response:dampingFraction:)
struct SpringValue {
    var value: CGFloat
    var target: CGFloat
    private var velocity: CGFloat = 0
    private let stiffness: CGFloat
    private let damping: CGFloat

    init(_ value: CGFloat, response: Double = Motion.response, dampingFraction: Double = Motion.damping) {
        self.value = value
        self.target = value
        stiffness = pow(2 * .pi / response, 2)
        damping = 4 * .pi * dampingFraction / response
    }

    mutating func step(_ dt: CFTimeInterval) {
        let force = -stiffness * (value - target) - damping * velocity
        velocity += force * dt
        value += velocity * dt
    }

    var isSettled: Bool {
        abs(velocity) < 2 && abs(value - target) < 0.3
    }

    mutating func settle() {
        value = target
        velocity = 0
    }
}

/// Что знает о трее только интерфейс, а не таймер
@MainActor
final class TrayState: ObservableObject {
    /// Растёт на каждом левом клике по иконке. По нему иконка «нажимается», как лапка в paw
    @Published var clicks = 0
}

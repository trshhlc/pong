//
//  PongApp.swift
//  Pong
//
//  Таймер и помодоро в трее macOS. Окна в Dock нет (LSUIElement),
//  всё живёт в кнопке строки меню и окне под ней.
//

import SwiftUI

@main
struct PongApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        Settings { EmptyView() }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var model: TimerModel?
    private var alerts: Alerts?
    private var popup: PopupController?
    private var statusItem: StatusItemController?
#if DEBUG
    private var labWindow: NSWindow?
#endif

    func applicationDidFinishLaunching(_ notification: Notification) {
#if DEBUG
        if CommandLine.arguments.contains("--category-lab") {
            showLab(CategoryLab(), title: "Pong · Категории")
            return
        }
        if CommandLine.arguments.contains("--ruler-lab") {
            showLab(RulerLab(), title: "Pong · Ruler Lab")
            return
        }
#endif
        let model = TimerModel()
        let alerts = Alerts()
        let popup = PopupController(model: model)
        statusItem = StatusItemController(model: model, popup: popup)

        model.onEvent = { [weak self, weak alerts] event in
            if case .countdownBeat(0) = event { self?.statusItem?.finishCountdown() }
            alerts?.handle(event)
        }
        alerts.requestPermission()

        // После сна Mac сразу пересчитываем остаток, не дожидаясь следующего тика
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak model] _ in
            MainActor.assumeIsolated { model?.refresh() }
        }

        self.model = model
        self.alerts = alerts
        self.popup = popup
    }

#if DEBUG
    private func showLab<Content: View>(_ content: Content, title: String) {
        NSApp.setActivationPolicy(.regular)
        let window = NSWindow(contentViewController: NSHostingController(rootView: content))
        window.title = title
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.isReleasedWhenClosed = false
        window.center()
        window.makeKeyAndOrderFront(nil)
        labWindow = window
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        labWindow != nil
    }
#endif
}

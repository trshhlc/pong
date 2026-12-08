import AppKit
import QuartzCore

@MainActor
final class CountdownOverlay {
    private let size = NSSize(width: 116, height: 72)
    private let label = NSTextField(labelWithString: TimeFormat.clock(0))
    private var panel: PopupPanel?
    private var finishTask: Task<Void, Never>?
    private var restingFrame = NSRect.zero
    private var isShowing = false
    private var transition = 0

    private var extend: (() -> Void)?
    private var flow: (() -> Void)?
    private lazy var extendButton = NSButton(title: "+5 min", target: self, action: #selector(addFive))
    private lazy var flowButton = NSButton(title: "flow", target: self, action: #selector(startFlow))
    @objc private func addFive() { extend?() }
    @objc private func startFlow() { flow?() }

    func show(_ seconds: Int, below button: NSStatusBarButton, color: NSColor,
              extend: (() -> Void)?, flow: (() -> Void)?) {
        guard let window = button.window else { return }
        let panel = self.panel ?? makePanel()
        self.panel = panel
        finishTask?.cancel()
        finishTask = nil
        label.stringValue = TimeFormat.clock(seconds)
        label.textColor = color
        self.extend = extend
        self.flow = flow
        extendButton.isHidden = extend == nil
        flowButton.isHidden = flow == nil
        panel.ignoresMouseEvents = extend == nil
        label.frame.origin.y = (size.height - label.frame.height) / 2 + (extend == nil ? 0 : 9)

        guard !isShowing else { return }
        let anchor = window.convertToScreen(button.convert(button.bounds, to: nil))
        var x = anchor.midX - size.width / 2
        if let visible = (window.screen ?? NSScreen.main)?.visibleFrame {
            x = min(max(x, visible.minX + 6), visible.maxX - size.width - 6)
        }
        restingFrame = NSRect(origin: NSPoint(x: x, y: anchor.minY - size.height - 6), size: size)
        if !panel.isVisible {
            panel.setFrame(restingFrame.offsetBy(dx: 0, dy: 5), display: false)
            panel.alphaValue = 0
            panel.orderFrontRegardless()
        }
        animate(panel, showing: true)
    }

    func finish() {
        guard isShowing else { return }
        extendButton.isHidden = true
        flowButton.isHidden = true
        panel?.ignoresMouseEvents = true
        label.stringValue = TimeFormat.clock(0)
        finishTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(550))
            guard !Task.isCancelled else { return }
            self?.hide()
        }
    }

    func hide(keepZero: Bool = false) {
        if keepZero && finishTask != nil { return }
        finishTask?.cancel()
        finishTask = nil
        if isShowing, let panel { animate(panel, showing: false) }
    }

    private func animate(_ panel: PopupPanel, showing: Bool) {
        isShowing = showing
        transition += 1
        let current = transition
        let destination = showing ? restingFrame : restingFrame.offsetBy(dx: 0, dy: 5)
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = showing ? 0.27 : 0.23
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            panel.animator().setFrame(destination, display: true)
            panel.animator().alphaValue = showing ? 1 : 0
        }, completionHandler: { [weak self, weak panel] in
            MainActor.assumeIsolated {
                // Прежнее скрытие не должно закрыть окно, которое уже показали снова.
                if !showing, self?.transition == current { panel?.orderOut(nil) }
            }
        })
    }

    private func makePanel() -> PopupPanel {
        let panel = PopupPanel(size: size, acceptsKeyboard: false)
        panel.ignoresMouseEvents = true

        let background = NSVisualEffectView(frame: NSRect(origin: .zero, size: size))
        background.material = .popover
        background.blendingMode = .behindWindow
        background.state = .active
        background.maskImage = .roundedMask(radius: Metrics.popupCorner)
        label.font = .monospacedDigitSystemFont(ofSize: 40, weight: .light)
        label.alignment = .center
        label.sizeToFit()
        label.frame = NSRect(x: 0, y: (size.height - label.frame.height) / 2,
                             width: size.width, height: label.frame.height)
        background.addSubview(label)
        for (index, button) in [extendButton, flowButton].enumerated() {
            button.isBordered = false
            button.font = .systemFont(ofSize: 12)
            button.frame = NSRect(x: 6 + index * 52, y: 3, width: 52, height: 20)
            background.addSubview(button)
        }
        panel.contentView = background
        return panel
    }
}

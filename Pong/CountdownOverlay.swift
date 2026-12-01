import AppKit

@MainActor
final class CountdownOverlay {
    private let size = NSSize(width: 116, height: 72)
    private let label = NSTextField(labelWithString: TimeFormat.clock(0))
    private var panel: PopupPanel?
    private var finishTask: Task<Void, Never>?

    func show(_ seconds: Int, below button: NSStatusBarButton) {
        guard let window = button.window else { return }
        let panel = self.panel ?? makePanel()
        self.panel = panel
        finishTask?.cancel()
        finishTask = nil
        label.stringValue = TimeFormat.clock(seconds)

        if !panel.isVisible {
            let anchor = window.convertToScreen(button.convert(button.bounds, to: nil))
            var x = anchor.midX - size.width / 2
            if let visible = (window.screen ?? NSScreen.main)?.visibleFrame {
                x = min(max(x, visible.minX + 6), visible.maxX - size.width - 6)
            }
            panel.setFrameOrigin(NSPoint(x: x, y: anchor.minY - size.height - 6))
            panel.orderFrontRegardless()
        }
    }

    func finish() {
        guard panel?.isVisible == true else { return }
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
        panel?.orderOut(nil)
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
        panel.contentView = background
        return panel
    }
}

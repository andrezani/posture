import AppKit

/// Puts every screen slowly out of focus. Never takes clicks, and stays out of screen sharing.
@MainActor
final class ScreenBlur {
    private var windows: [NSWindow] = []
    private var level = 0.0

    func set(_ new: Double) {
        guard abs(new - level) > 0.001 || (new == 0 && level != 0) else { return }
        level = new
        if new <= 0 {
            windows.forEach { $0.orderOut(nil) }
            windows = []
            return
        }
        if windows.count != NSScreen.screens.count { build() }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.25
            windows.forEach { $0.animator().alphaValue = new }
        }
    }

    private func build() {
        windows.forEach { $0.orderOut(nil) }
        windows = NSScreen.screens.map { screen in
            let window = OverlayWindow.make(frame: screen.frame, level: .floating)
            let blur = NSVisualEffectView()
            blur.blendingMode = .behindWindow
            blur.material = .fullScreenUI
            blur.state = .active
            window.contentView = blur
            window.alphaValue = 0
            window.setFrame(screen.frame, display: true)
            window.orderFrontRegardless()
            return window
        }
    }
}

enum OverlayWindow {
    /// A see-through window over everything, on every space.
    @MainActor
    static func make(frame: NSRect, level: NSWindow.Level, clickable: Bool = false) -> NSPanel {
        let window = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = !clickable
        window.level = level
        window.sharingType = .none
        window.isReleasedWhenClosed = false
        window.hidesOnDeactivate = false
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        return window
    }
}

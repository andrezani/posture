import AppKit
import SwiftUI

/// A soft glow around the edge of every screen, shown for a moment when a nudge fires.
/// It never takes clicks and is left out of screen sharing and recordings.
@MainActor
final class NudgeOverlay {
    static let shared = NudgeOverlay()

    private var windows: [NSWindow] = []
    private var generation = 0

    enum Style {
        /// Warm: posture has slipped.
        case posture
        /// Cool: time to stand up.
        case standUp

        var colors: [Color] {
            switch self {
            case .posture: [Color(hex: 0xFF8A3D), Color(hex: 0xFF3D6E)]
            case .standUp: [Color(hex: 0x22D3EE), Color(hex: 0x3B82F6)]
            }
        }
    }

    func flash(_ style: Style = .posture) {
        dismiss()
        generation += 1
        let current = generation

        for screen in NSScreen.screens {
            let window = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.isOpaque = false
            window.backgroundColor = .clear
            window.hasShadow = false
            window.ignoresMouseEvents = true
            window.level = .screenSaver
            window.sharingType = .none
            window.isReleasedWhenClosed = false
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            window.contentView = NSHostingView(rootView: EdgeGlow(style: style))
            window.setFrame(screen.frame, display: true)
            window.orderFrontRegardless()
            windows.append(window)
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + EdgeGlow.totalDuration + 0.2) { [weak self] in
            guard let self, self.generation == current else { return }
            self.dismiss()
        }
    }

    private func dismiss() {
        windows.forEach { $0.orderOut(nil) }
        windows.removeAll()
    }
}

struct EdgeGlow: View {
    static let totalDuration: TimeInterval = 2.6
    private static let rings = 36
    private static let depth: CGFloat = 84

    var style: NudgeOverlay.Style = .posture
    /// True draws the glow at full strength straight away (for still renders).
    var startsVisible = false
    @State private var visible = false

    var body: some View {
        let gradient = LinearGradient(colors: style.colors, startPoint: .topLeading, endPoint: .bottomTrailing)
        ZStack {
            // Each ring is wider and fainter than the last, so the light fades inwards.
            ForEach(1...Self.rings, id: \.self) { ring in
                let t = Double(ring) / Double(Self.rings)
                Rectangle()
                    .strokeBorder(gradient, lineWidth: Self.depth * t * t)
                    .opacity(0.05)
            }
        }
        .compositingGroup()
        .opacity(visible || startsVisible ? 1 : 0)
        .ignoresSafeArea()
        .onAppear {
            withAnimation(.easeOut(duration: 0.5)) { visible = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                withAnimation(.easeIn(duration: 1.0)) { visible = false }
            }
        }
        .accessibilityHidden(true)
    }
}

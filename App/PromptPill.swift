import AppKit
import SwiftUI

/// A small dark pill at the top of the screen in use. One at a time.
@MainActor
final class PromptPill: ObservableObject {
    static let shared = PromptPill()

    struct Content: Equatable {
        enum Kind { case eyes, blink, posture, lock, stretch, praise }
        var kind: Kind
        var title: String
        var detail: String?
        /// 0...1 draws a ring around the icon.
        var progress: Double?
    }

    @Published private(set) var content: Content?
    fileprivate var onStart: (() -> Void)?
    private var window: NSPanel?
    private var hideAt: Date?
    private var timer: Timer?

    var kind: Content.Kind? { content?.kind }

    /// - Parameters:
    ///   - seconds: how long it stays. Nil: until changed or dismissed.
    ///   - onStart: adds Start and Later buttons.
    func show(_ new: Content, for seconds: TimeInterval?, onStart: (() -> Void)? = nil) {
        self.onStart = onStart
        let wasShown = window != nil
        withAnimation(.snappy(duration: 0.3)) { content = new }
        hideAt = seconds.map { Date().addingTimeInterval($0) }
        timer?.invalidate()
        timer = seconds.map { delay in
            Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.dismiss() }
            }
        }
        if !wasShown { open() }
        window?.ignoresMouseEvents = onStart == nil
    }

    func dismiss(_ kind: Content.Kind? = nil) {
        guard content != nil, kind == nil || content?.kind == kind else { return }
        timer?.invalidate()
        timer = nil
        withAnimation(.easeIn(duration: 0.2)) { content = nil }
        let closing = window
        window = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { closing?.orderOut(nil) }
    }

    private func open() {
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main else { return }
        let size = NSSize(width: 460, height: 90)
        let frame = NSRect(x: screen.frame.midX - size.width / 2, y: screen.visibleFrame.maxY - size.height - 4,
                           width: size.width, height: size.height)
        let panel = OverlayWindow.make(frame: frame, level: .screenSaver, clickable: true)
        panel.contentView = NSHostingView(rootView: PillHost(pill: self))
        panel.setFrame(frame, display: true)
        panel.orderFrontRegardless()
        window = panel
    }
}

private struct PillHost: View {
    @ObservedObject var pill: PromptPill

    var body: some View {
        ZStack {
            if let content = pill.content {
                PillView(content: content, start: pill.onStart.map { start in { pill.dismiss(); start() } },
                         later: { pill.dismiss() })
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct PillView: View {
    let content: PromptPill.Content
    var start: (() -> Void)?
    var later: () -> Void = {}

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                Circle().stroke(color.opacity(0.25), lineWidth: 3)
                if let progress = content.progress {
                    Circle()
                        .trim(from: 0, to: progress)
                        .stroke(color, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .animation(.linear(duration: 0.25), value: progress)
                }
                Image(systemName: symbol)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(color)
            }
            .frame(width: 38, height: 38)

            VStack(alignment: .leading, spacing: 1) {
                Text(content.title)
                    .font(.system(size: 14, weight: .semibold))
                    .monospacedDigit()
                if let detail = content.detail {
                    Text(detail)
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.7))
                }
            }
            .fixedSize()

            if let start {
                Button("Later", action: later)
                    .buttonStyle(PillAction(color: .white.opacity(0.14), text: .white))
                    .padding(.leading, 4)
                Button("Start", action: start)
                    .buttonStyle(PillAction(color: color, text: .black))
            }
        }
        .foregroundStyle(.white)
        .padding(.leading, 10)
        .padding(.trailing, start == nil ? 20 : 12)
        .padding(.vertical, 9)
        .background(Color(hex: 0x15181E), in: Capsule(style: .circular))
        .overlay(Capsule(style: .circular).strokeBorder(.white.opacity(0.12), lineWidth: 1))
        .shadow(color: .black.opacity(0.3), radius: 8, y: 3)
    }

    private var symbol: String {
        switch content.kind {
        case .eyes: "eye"
        case .blink: "eye.trianglebadge.exclamationmark"
        case .posture: "figure.seated.side.right"
        case .lock: "lock.fill"
        case .stretch: "figure.flexibility"
        case .praise: "checkmark"
        }
    }

    private var color: Color {
        switch content.kind {
        case .eyes, .blink: Color(hex: 0x5EEAD4)
        case .posture: Color(hex: 0xFDBA74)
        case .lock: Color(hex: 0xFDA4AF)
        case .stretch: Color(hex: 0x93C5FD)
        case .praise: Color(hex: 0x86EFAC)
        }
    }
}

private struct PillAction: ButtonStyle {
    let color: Color
    let text: Color

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(text)
            .padding(.horizontal, 13)
            .frame(height: 28)
            .background(color.opacity(configuration.isPressed ? 0.7 : 1), in: Capsule())
            .contentShape(Capsule())
    }
}

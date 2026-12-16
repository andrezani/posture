import AppKit
import PostureCore
import SwiftUI

/// Runs a guided neck stretch in a small window in the middle of the screen.
@MainActor
final class StretchSession: ObservableObject {
    @Published private(set) var coach = StretchCoach()
    @Published private(set) var seesHead = true
    @Published private(set) var isRunning = false

    private var window: NSPanel?
    private var unseenFor: TimeInterval = 0
    private var openFor: TimeInterval = 0
    private var onEnd: ((Int) -> Void)?

    /// `onEnd` gets the number of reps that were really done.
    func start(onEnd: @escaping (Int) -> Void) {
        guard !isRunning else { return }
        coach = StretchCoach()
        seesHead = true
        unseenFor = 0
        openFor = 0
        isRunning = true
        self.onEnd = onEnd

        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        let size = NSSize(width: 320, height: 420)
        let area = screen?.visibleFrame ?? NSRect(origin: .zero, size: size)
        let frame = NSRect(x: area.midX - size.width / 2, y: area.midY - size.height / 2, width: size.width, height: size.height)
        let panel = OverlayWindow.make(frame: frame, level: .floating, clickable: true)
        panel.isMovableByWindowBackground = true
        panel.contentView = NSHostingView(rootView: StretchView(session: self))
        panel.setFrame(frame, display: true)
        panel.orderFrontRegardless()
        window = panel
    }

    func update(pose: HeadPose?, dt: TimeInterval) {
        guard isRunning else { return }
        openFor += dt
        unseenFor = pose == nil ? unseenFor + dt : 0
        if seesHead != (unseenFor < 1.5) { seesHead.toggle() }
        if coach.update(pose: pose, dt: dt) { Nudger.play("Pop", volume: 0.5) }
        if coach.phase == .done {
            Nudger.play("Glass", volume: 0.5)
            end()
        } else if openFor > 5 * 60 {
            end()
        }
    }

    func skip() {
        coach.skip()
        if coach.phase == .done { end() }
    }

    func end() {
        guard isRunning else { return }
        isRunning = false
        window?.orderOut(nil)
        window = nil
        onEnd?(coach.completed)
        onEnd = nil
    }

    #if DEBUG
    static func demo() -> StretchSession {
        let session = StretchSession()
        for _ in 0..<7 { _ = session.coach.update(pose: .init(roll: 0, yaw: 0, pitch: 0), dt: 0.25) }
        for _ in 0..<8 { _ = session.coach.update(pose: .init(roll: 22, yaw: 0, pitch: 0), dt: 0.25) }
        return session
    }
    #endif
}

struct StretchView: View {
    @ObservedObject var session: StretchSession

    var body: some View {
        let coach = session.coach
        VStack(spacing: 14) {
            HStack(spacing: 5) {
                ForEach(0..<StretchCoach.Exercise.allCases.count, id: \.self) { step in
                    Capsule()
                        .fill(.white.opacity(step < coach.index ? 0.9 : (step == coach.index ? 0.5 : 0.18)))
                        .frame(height: 4)
                }
            }

            StretchFigure(exercise: coach.exercise, reach: coach.reach, held: coach.held, side: coach.side, phase: coach.phase)
                .frame(height: 190)

            VStack(spacing: 4) {
                Text(coach.phase == .settling ? "Sit tall, look ahead" : coach.exercise.title)
                    .font(.system(size: 20, weight: .semibold))
                Text(instruction)
                    .font(.system(size: 13))
                    .opacity(0.8)
                    .multilineTextAlignment(.center)
                    .frame(height: 34, alignment: .top)
            }

            HStack(spacing: 6) {
                ForEach(0..<coach.exercise.reps, id: \.self) { rep in
                    Circle()
                        .fill(.white.opacity(rep < coach.reps ? 1 : 0.22))
                        .frame(width: 8, height: 8)
                }
            }

            HStack(spacing: 8) {
                Button("Stop") { session.end() }
                Button("Skip") { session.skip() }
            }
            .buttonStyle(StretchButton())
        }
        .foregroundStyle(.white)
        .padding(20)
        .frame(width: 320, height: 420)
        .background(
            LinearGradient(colors: [Color(hex: 0x2F74E8), Color(hex: 0x1E3A8A)], startPoint: .topLeading, endPoint: .bottomTrailing),
            in: RoundedRectangle(cornerRadius: 26, style: .continuous)
        )
        .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous).strokeBorder(.white.opacity(0.18), lineWidth: 1))
    }

    private var instruction: String {
        guard session.seesHead else { return "I can't see your head. Face the camera or put your AirPods in" }
        let coach = session.coach
        switch coach.phase {
        case .settling: return "Finding your middle"
        case .hold: return "Hold it there"
        case .back: return "Slowly back to the middle"
        case .done: return "Done"
        case .go:
            switch coach.exercise {
            case .tilt: return coach.side == 0 ? "Either side first. Slowly, shoulders down" : "Now the other side"
            case .turn: return coach.side == 0 ? "Either side first. Keep your chin level" : "Now the other side"
            case .chin: return "Let your head hang, no pushing"
            }
        }
    }
}

private struct StretchButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .frame(maxWidth: .infinity)
            .frame(height: 34)
            .background(.white.opacity(configuration.isPressed ? 0.28 : 0.16), in: Capsule())
            .contentShape(Capsule())
    }
}

/// Head and shoulders from the front, moving the way the person does.
private struct StretchFigure: View {
    let exercise: StretchCoach.Exercise
    let reach: Double
    let held: Double
    let side: Double
    let phase: StretchCoach.Phase

    var body: some View {
        ZStack {
            Circle().stroke(.white.opacity(0.15), lineWidth: 6)
            Circle()
                .trim(from: 0, to: held)
                .stroke(.white, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.linear(duration: 0.25), value: held)

            // Shoulders
            Capsule()
                .fill(.white)
                .frame(width: 112, height: 26)
                .offset(y: 62)

            // Neck and head turn about the base of the neck.
            ZStack {
                Capsule()
                    .fill(.white)
                    .frame(width: 22, height: 50)
                    .offset(y: 28)
                Ellipse()
                    .fill(.white)
                    .frame(width: 64, height: 76)
                    .overlay(face)
                    .offset(y: -24 + (exercise == .chin ? 14 * abs(reach) : 0))
            }
            .rotationEffect(.degrees(exercise == .tilt ? reach * 28 : 0), anchor: UnitPoint(x: 0.5, y: 0.95))
            .animation(.spring(duration: 0.4), value: reach)
        }
        .accessibilityHidden(true)
    }

    private var face: some View {
        HStack(spacing: 15) {
            Capsule().frame(width: 6, height: 9)
            Capsule().frame(width: 6, height: 9)
        }
        .foregroundStyle(Color(hex: 0x2558B8))
        .offset(x: exercise == .turn ? reach * 20 : 0, y: exercise == .chin ? 4 + 16 * abs(reach) : -2)
    }
}

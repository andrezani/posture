import AppKit
import PostureCore
import SwiftUI

/// How bent the drawn figure is. Everything is 0 when sitting on the baseline.
struct FigurePose: Equatable {
    /// 0 = upright, 1 = fully slumped.
    var slump: Double = 0
    /// 0 = baseline distance, 1 = far into the screen.
    var lean: Double = 0
    /// Degrees the head looks down (negative = up).
    var headPitch: Double = 0
    /// 0 = on the chair, 1 = standing at a raised desk.
    var stand: Double = 0

    static let ideal = FigurePose()

    init(slump: Double = 0, lean: Double = 0, headPitch: Double = 0, standing: Bool = false) {
        self.slump = slump
        self.lean = lean
        self.headPitch = headPitch
        stand = standing ? 1 : 0
    }

    /// The same way of working, on the baseline.
    var upright: FigurePose {
        var pose = FigurePose()
        pose.stand = stand
        return pose
    }

    /// A drift at its limit bends the figure about two thirds of the way.
    init(assessment: Assessment?, standing: Bool = false) {
        stand = standing ? 1 : 0
        guard let assessment else { return }
        let slumping = assessment.ratios[.slumping] ?? 0
        let headDown = assessment.ratios[.headDown] ?? 0
        slump = min(max(slumping, headDown * 0.6) / 1.5, 1)
        lean = min((assessment.ratios[.leaningIn] ?? 0) / 1.5, 1)
        if let pitch = assessment.headPitchDelta {
            headPitch = min(max(-pitch, -20), 50)
        } else {
            headPitch = slump * 25
        }
    }
}

/// A person at a desk, seen from the side, in a unit space where the seated hip is the origin,
/// x points at the screen and y points up. Standing lifts the hip, the desk and the laptop.
struct FigureGeometry {
    var pose: FigurePose
    var headRadius: Double = 0.17

    /// How far standing lifts the hip and the desk.
    static let rise = 0.46
    private static let step = 0.10

    /// The space the figure needs. Taller when standing, so the figure is drawn a little smaller.
    static func bounds(stand: Double) -> CGRect {
        CGRect(x: -0.40, y: -0.64, width: 1.68, height: 2.18 + rise * stand)
    }

    static func iconBounds(stand: Double) -> CGRect {
        CGRect(x: -0.30, y: -0.68, width: 1.28, height: 2.36 + rise * stand)
    }

    private static let torso = 0.95
    private static let neck = 0.36
    private static let floor = -0.56

    var hip: CGPoint { CGPoint(x: Self.step * pose.stand, y: Self.rise * pose.stand) }

    private var hand: CGPoint { CGPoint(x: 0.66 + Self.step * pose.stand, y: 0.56 + Self.rise * pose.stand) }

    private var torsoAngle: Double { (pose.lean * 14 + pose.slump * 13) * .pi / 180 }

    var shoulder: CGPoint {
        CGPoint(x: hip.x + sin(torsoAngle) * Self.torso, y: hip.y + cos(torsoAngle) * Self.torso)
    }

    /// Pulls the middle of the spine backwards as the slump grows, giving the C curve.
    var spineControl: CGPoint {
        let bulge = 0.03 + 0.17 * pose.slump
        return CGPoint(x: (hip.x + shoulder.x) / 2 - cos(torsoAngle) * bulge,
                       y: (hip.y + shoulder.y) / 2 + sin(torsoAngle) * bulge)
    }

    /// Knee, ankle and toe: bent over the seat when sitting, straight down when standing.
    private var leg: [CGPoint] {
        func blend(_ seated: Double, _ standing: Double) -> Double { seated + (standing - seated) * pose.stand }
        return [
            CGPoint(x: blend(0.50, hip.x + 0.03), y: blend(0, (hip.y + Self.floor) / 2)),
            CGPoint(x: blend(0.54, hip.x), y: Self.floor),
            CGPoint(x: blend(0.72, hip.x + 0.18), y: Self.floor),
        ]
    }

    var head: CGPoint {
        let angle = torsoAngle + (pose.slump * 28 + max(pose.headPitch, 0) * 0.35) * .pi / 180
        return CGPoint(x: shoulder.x + sin(angle) * Self.neck, y: shoulder.y + cos(angle) * Self.neck)
    }

    /// Direction the face points, in radians from the horizontal.
    private var faceAngle: Double { -(pose.headPitch + pose.slump * 8) * .pi / 180 }

    var nose: [CGPoint] {
        let spread = 0.44
        return [
            CGPoint(x: head.x + cos(faceAngle + spread) * headRadius * 0.96, y: head.y + sin(faceAngle + spread) * headRadius * 0.96),
            CGPoint(x: head.x + cos(faceAngle) * headRadius * 1.42, y: head.y + sin(faceAngle) * headRadius * 1.42),
            CGPoint(x: head.x + cos(faceAngle - spread) * headRadius * 0.96, y: head.y + sin(faceAngle - spread) * headRadius * 0.96),
        ]
    }

    /// Two-bone arm from the shoulder to a hand resting on the keyboard.
    var elbow: CGPoint {
        let upper = 0.44, fore = 0.42
        let dx = hand.x - shoulder.x, dy = hand.y - shoulder.y
        let reach = min(max(hypot(dx, dy), abs(upper - fore) + 0.02), upper + fore - 0.02)
        let base = atan2(dy, dx)
        let inner = acos(min(max((upper * upper + reach * reach - fore * fore) / (2 * upper * reach), -1), 1))
        return CGPoint(x: shoulder.x + cos(base - inner) * upper, y: shoulder.y + sin(base - inner) * upper)
    }

    struct Parts: OptionSet {
        let rawValue: Int
        static let spine = Parts(rawValue: 1)
        static let legs = Parts(rawValue: 2)
        static let arm = Parts(rawValue: 4)
        static let all: Parts = [.spine, .legs, .arm]
    }

    func bodyPath(_ layout: FigureLayout, parts: Parts) -> CGPath {
        let path = CGMutablePath()
        if parts.contains(.legs) {
            path.move(to: layout.point(hip))
            for point in leg { path.addLine(to: layout.point(point)) }
        }
        if parts.contains(.spine) {
            path.move(to: layout.point(hip))
            path.addQuadCurve(to: layout.point(shoulder), control: layout.point(spineControl))
            path.addLine(to: layout.point(head))
        }
        if parts.contains(.arm) {
            path.move(to: layout.point(shoulder))
            path.addLine(to: layout.point(elbow))
            path.addLine(to: layout.point(hand))
        }
        return path
    }

    func headPath(_ layout: FigureLayout) -> CGPath {
        let path = CGMutablePath()
        let center = layout.point(head)
        let radius = headRadius * layout.scale
        path.addEllipse(in: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
        let tip = nose.map(layout.point)
        path.move(to: tip[0])
        path.addLine(to: tip[1])
        path.addLine(to: tip[2])
        path.closeSubpath()
        return path
    }

    static func chairPath(_ layout: FigureLayout) -> CGPath {
        let path = CGMutablePath()
        func line(_ points: [(Double, Double)]) {
            path.addLines(between: points.map { layout.point(CGPoint(x: $0.0, y: $0.1)) })
        }
        line([(-0.31, 0.74), (-0.25, -0.10), (0.40, -0.10)])       // back and seat
        line([(0.08, -0.10), (0.08, -0.58)])                        // stem
        line([(-0.14, -0.58), (0.30, -0.58)])                       // base
        return path
    }

    /// Desk and laptop, raised when standing.
    static func deskPath(_ layout: FigureLayout, stand: Double) -> CGPath {
        let path = CGMutablePath()
        let lift = rise * stand
        func line(_ points: [(Double, Double)]) {
            path.addLines(between: points.map { layout.point(CGPoint(x: $0.0, y: $0.1)) })
        }
        line([(0.50, 0.48 + lift), (1.24, 0.48 + lift)])                                   // top
        line([(1.12, 0.48 + lift), (1.12, -0.58)])                                         // leg
        line([(0.60, 0.53 + lift), (0.98, 0.53 + lift), (1.09, 1.00 + lift)])              // laptop
        return path
    }
}

/// Fits the figure's unit space into a view rectangle (y pointing down).
struct FigureLayout {
    let rect: CGRect
    var bounds = FigureGeometry.bounds(stand: 0)

    var scale: CGFloat { min(rect.width / bounds.width, rect.height / bounds.height) }

    func point(_ p: CGPoint) -> CGPoint {
        let s = scale
        return CGPoint(
            x: rect.midX - bounds.width * s / 2 + (p.x - bounds.minX) * s,
            y: rect.midY + bounds.height * s / 2 - (p.y - bounds.minY) * s
        )
    }
}

// MARK: - SwiftUI

private typealias PoseData = AnimatablePair<AnimatablePair<Double, Double>, AnimatablePair<Double, Double>>

private extension FigurePose {
    var animatable: PoseData {
        get { PoseData(AnimatablePair(slump, lean), AnimatablePair(headPitch, stand)) }
        set {
            slump = newValue.first.first
            lean = newValue.first.second
            headPitch = newValue.second.first
            stand = newValue.second.second
        }
    }

    func layout(in rect: CGRect) -> FigureLayout {
        FigureLayout(rect: rect, bounds: FigureGeometry.bounds(stand: stand))
    }
}

private struct FigureBody: Shape {
    var pose: FigurePose
    var parts: FigureGeometry.Parts

    var animatableData: PoseData {
        get { pose.animatable }
        set { pose.animatable = newValue }
    }

    func path(in rect: CGRect) -> Path {
        Path(FigureGeometry(pose: pose).bodyPath(pose.layout(in: rect), parts: parts))
    }
}

private struct FigureHead: Shape {
    var pose: FigurePose

    var animatableData: PoseData {
        get { pose.animatable }
        set { pose.animatable = newValue }
    }

    func path(in rect: CGRect) -> Path {
        Path(FigureGeometry(pose: pose).headPath(pose.layout(in: rect)))
    }
}

/// The chair or the desk. Only `stand` matters: it raises the desk and resizes the scene.
private struct FigureFurniture: Shape {
    var stand: Double
    var chair: Bool

    var animatableData: Double {
        get { stand }
        set { stand = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let layout = FigureLayout(rect: rect, bounds: FigureGeometry.bounds(stand: stand))
        return Path(chair ? FigureGeometry.chairPath(layout) : FigureGeometry.deskPath(layout, stand: stand))
    }
}

/// The person at the desk. `pose` bends them; a faint outline shows where the baseline is.
struct FigureView: View {
    var pose: FigurePose
    /// False draws only the empty chair and desk.
    var showsPerson = true

    var body: some View {
        GeometryReader { geometry in
            let scale = pose.layout(in: CGRect(origin: .zero, size: geometry.size)).scale
            let limb = StrokeStyle(lineWidth: 0.095 * scale, lineCap: .round, lineJoin: .round)
            let thin = StrokeStyle(lineWidth: 0.035 * scale, lineCap: .round, lineJoin: .round)
            let drift = max(pose.slump, pose.lean)

            ZStack {
                // Standing, the chair is still there but out of use.
                FigureFurniture(stand: pose.stand, chair: true)
                    .stroke(.white.opacity(0.38 - 0.24 * pose.stand), style: thin)
                FigureFurniture(stand: pose.stand, chair: false)
                    .stroke(.white.opacity(0.38), style: thin)

                if showsPerson {
                    // Where the baseline is, once the figure has moved off it.
                    Group {
                        FigureBody(pose: pose.upright, parts: .spine).stroke(.white, style: limb)
                        FigureHead(pose: pose.upright).fill(.white)
                    }
                    .opacity(drift > 0.2 ? 0.22 : 0)

                    FigureBody(pose: pose, parts: .all).stroke(.white, style: limb)
                    FigureHead(pose: pose).fill(.white)
                }
            }
            .animation(.spring(duration: 0.55, bounce: 0.15), value: pose)
            .animation(.easeInOut(duration: 0.3), value: showsPerson)
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Menu bar

enum FigureIcon {
    /// The same figure, drawn small for the menu bar. Without a tint it is a template image.
    static func image(pose: FigurePose, tint: NSColor?) -> NSImage {
        let size = NSSize(width: 15, height: 18)
        let image = NSImage(size: size, flipped: true) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            let layout = FigureLayout(rect: rect.insetBy(dx: 0.5, dy: 0.5), bounds: FigureGeometry.iconBounds(stand: pose.stand))
            let geometry = FigureGeometry(pose: pose, headRadius: 0.26)
            let color = (tint ?? .black).cgColor
            context.setStrokeColor(color)
            context.setFillColor(color)
            context.setLineWidth(1.9)
            context.setLineCap(.round)
            context.setLineJoin(.round)
            // Standing side-on is a straight line: the arm on the desk is what makes it a person.
            context.addPath(geometry.bodyPath(layout, parts: pose.stand > 0.5 ? .all : [.spine, .legs]))
            context.strokePath()
            context.addPath(geometry.headPath(layout))
            context.fillPath()
            return true
        }
        image.isTemplate = tint == nil
        image.accessibilityDescription = "Posture"
        return image
    }
}

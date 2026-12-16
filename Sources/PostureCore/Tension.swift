import Foundation

/// Small habits that come with stress.
public enum TensionKind: String, CaseIterable, Codable, Sendable {
    case mouth, jaw, face, shoulders

    public var phrase: String {
        switch self {
        case .mouth: "fingers at your mouth"
        case .jaw: "hand on your jaw"
        case .face: "rubbing your face"
        case .shoulders: "raised shoulders"
        }
    }
}

extension HandAtFace {
    /// Which part of the face a hand is on. `tips` are the fingertips; `joints` every joint seen.
    /// The face box runs roughly from the brows to the chin, with the mouth about a fifth of the way up.
    public static func zone(joints: [Point], tips: [Point], faceX: Double, faceWidth: Double,
                            faceBottom: Double, faceHeight: Double) -> TensionKind? {
        guard touches(joints: joints, faceX: faceX, faceWidth: faceWidth, faceBottom: faceBottom, faceHeight: faceHeight) else {
            return nil
        }
        func place(_ p: Point) -> (across: Double, up: Double) {
            (abs(p.x - faceX) / faceWidth, (p.y - faceBottom) / faceHeight)
        }
        let placed = tips.map(place)
        if placed.filter({ $0.across < 0.5 && $0.up > 0.45 && $0.up < 1.1 }).count >= 2 { return .face }
        if placed.contains(where: { $0.across < 0.2 && $0.up > 0.1 && $0.up < 0.35 }) { return .mouth }
        return .jaw
    }
}

/// Turns moments of tension into counted episodes.
public struct TensionRadar: Sendable {
    /// Seconds something has to last to count.
    public var minimum: TimeInterval = 1.5
    /// Gaps shorter than this belong to the same episode.
    public var gap: TimeInterval = 4

    private var running: [TensionKind: (seconds: TimeInterval, quiet: TimeInterval, counted: Bool)] = [:]

    public init() {}

    /// - Returns: seconds to add per kind, and the kinds whose episode just started counting.
    public mutating func update(active: Set<TensionKind>, dt: TimeInterval) -> (seconds: [TensionKind: TimeInterval], started: [TensionKind]) {
        var seconds: [TensionKind: TimeInterval] = [:]
        var started: [TensionKind] = []
        for kind in TensionKind.allCases {
            if active.contains(kind) {
                var entry = running[kind] ?? (0, 0, false)
                entry.seconds += dt
                entry.quiet = 0
                if entry.counted {
                    seconds[kind] = dt
                } else if entry.seconds >= minimum {
                    entry.counted = true
                    seconds[kind] = entry.seconds
                    started.append(kind)
                }
                running[kind] = entry
            } else if var entry = running[kind] {
                entry.quiet += dt
                running[kind] = entry.quiet >= gap ? nil : entry
            }
        }
        return (seconds, started)
    }

    /// Shoulders pulled up: the neck looks shorter although the head has not dropped.
    /// A slump shortens the neck too, but takes the head down with it.
    public static func shouldersRaised(camera: CameraReading, baseline: Baseline.Camera) -> Bool {
        guard let neck = camera.neckRatio, let usual = baseline.neckRatio, usual > 0, baseline.faceHeight > 0 else { return false }
        let drop = (baseline.faceCenterY - camera.faceCenterY) / baseline.faceHeight
        return 1 - neck / usual > 0.1 && drop < 0.06
    }
}

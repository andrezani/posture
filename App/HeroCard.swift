import PostureCore
import SwiftUI

/// The top of the panel: the figure that mirrors your posture, the score, and what to do about it.
struct HeroCard: View {
    @EnvironmentObject private var model: AppModel

    private var tone: Tone { Tone(status: model.status, calibrating: model.isCalibrating) }
    private var showsCameraBackdrop: Bool { model.isCalibrating && model.cameraState == .running }

    var body: some View {
        ZStack {
            HeroBackground(tone: tone)
            if showsCameraBackdrop {
                CameraPreview(session: model.camera.session)
                Color.black.opacity(0.35)
            }
            if case .collecting(let step, let progress) = model.calibration {
                CalibrationCountdown(step: step, progress: progress, standing: model.mode == .standing)
                    .transition(.opacity)
            } else {
                content
                    .transition(.opacity)
            }
        }
        .frame(height: 204)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(.white.opacity(0.14), lineWidth: 1)
        )
        .animation(.easeInOut(duration: 0.3), value: model.isCalibrating)
    }

    private var content: some View {
        VStack(spacing: 10) {
            HStack(alignment: .center, spacing: 6) {
                FigureView(pose: pose, showsPerson: model.status != .away)
                    .opacity(model.status == .paused ? 0.5 : 1)
                    .frame(width: 118)

                VStack(alignment: .leading, spacing: 2) {
                    if let score {
                        Text("POSTURE SCORE")
                            .font(.system(size: 10, weight: .semibold))
                            .kerning(0.6)
                            .opacity(0.75)
                        Text("\(score)")
                            .font(.system(size: 54, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .contentTransition(.numericText(value: Double(score)))
                            .animation(.snappy(duration: 0.35), value: score)
                            .padding(.vertical, -6)
                    } else {
                        Image(systemName: symbol)
                            .font(.system(size: 26, weight: .semibold))
                            .padding(.bottom, 6)
                    }
                    Text(title)
                        .font(.system(size: 16, weight: .semibold))
                        .fixedSize(horizontal: false, vertical: true)
                    Text(subtitle)
                        .font(.system(size: 12))
                        .opacity(0.85)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            HStack(spacing: 6) {
                SensorChip(symbol: "web.camera", text: model.cameraSummary.text, active: model.cameraSummary.healthy)
                SensorChip(symbol: "airpods.pro", text: model.airpodsSummary.text, active: model.airpodsSummary.healthy)
                Spacer(minLength: 0)
                if model.sittingMinutes >= 1 {
                    SensorChip(symbol: model.sittingOverdue ? "figure.stand" : "timer",
                               text: TodayCard.duration(TimeInterval(model.sittingMinutes * 60)),
                               active: true, highlighted: model.sittingOverdue)
                        .help(model.sittingOverdue
                              ? "You've been at your desk for a while. Stand up and move for a couple of minutes."
                              : "Time at your desk since your last break")
                }
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 14)
        .padding(.top, 12)
        .padding(.bottom, 12)
        .accessibilityElement(children: .combine)
    }

    private var pose: FigurePose {
        switch model.status {
        case .good, .slipping, .slouching: FigurePose(assessment: model.assessment, standing: model.mode == .standing)
        default: FigurePose(standing: model.mode == .standing)
        }
    }

    private var score: Int? {
        switch model.status {
        case .good, .slipping, .slouching: lookingAway ? nil : model.assessment?.score
        default: nil
        }
    }

    private var symbol: String {
        switch model.status {
        case .paused: "pause.fill"
        case .needsCalibration: "scope"
        case .away: "figure.walk"
        case .thinking: "brain.head.profile"
        case .good: "eye.slash"
        default: "ellipsis"
        }
    }

    private var noSensor: Bool {
        model.cameraState != .running && model.cameraState != .starting && !model.hasHead
    }

    private var title: String {
        switch model.status {
        case .paused: "Paused"
        case .needsCalibration: model.baseline == nil ? "Set your baseline" : "Recalibrate"
        case .away: model.isWalking ? "On the move" : (noSensor ? "No sensor" : "Nobody here")
        case .good: lookingAway ? "Looking away" : (model.mode == .standing ? "Standing tall" : "Sitting tall")
        case .slipping, .slouching: model.issues.first?.message ?? "Slouching"
        case .thinking: model.companion.stretch.isRunning ? "Stretching" : "Thinking"
        }
    }

    /// Turned away from the screen with nothing else to judge by.
    private var lookingAway: Bool {
        model.assessment.map { $0.lookingAway && $0.ratios.isEmpty } ?? false
    }

    private var subtitle: String {
        switch model.status {
        case .paused: "Camera and AirPods are off"
        case .needsCalibration:
            model.baseline == nil
                ? "\(model.mode == .standing ? "Stand" : "Sit") tall, look at the screen, then press Calibrate"
                : "The sensor in use wasn't part of the last calibration"
        case .away:
            model.isWalking ? "Good. Posture isn't judged while you walk"
                : (noSensor ? "Allow the camera or put your AirPods in" : "Waiting for you to come back")
        case .good: lookingAway ? "Posture isn't judged until you face the screen" : "Keep it up"
        case .slipping, .slouching: model.issues.first?.advice ?? "Sit tall"
        case .thinking: model.companion.stretch.isRunning ? "Posture isn't judged meanwhile" : "Hand on your face, so posture isn't judged"
        }
    }
}

private struct HeroBackground: View {
    let tone: Tone

    var body: some View {
        let colors = tone.gradient
        ZStack {
            LinearGradient(colors: [colors.start, colors.end], startPoint: .topLeading, endPoint: .bottomTrailing)
            RadialGradient(colors: [colors.glow.opacity(0.5), .clear], center: UnitPoint(x: 0.08, y: 0.0),
                           startRadius: 0, endRadius: 210)
            RadialGradient(colors: [.black.opacity(0.22), .clear], center: UnitPoint(x: 1.0, y: 1.1),
                           startRadius: 0, endRadius: 240)
        }
        .animation(.easeInOut(duration: 0.6), value: tone)
    }
}

private struct SensorChip: View {
    let symbol: String
    let text: String
    let active: Bool
    /// Solid white, for something that wants attention.
    var highlighted = false

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .semibold))
            Text(text)
                .font(.system(size: 11, weight: .medium))
                .lineLimit(1)
        }
        .padding(.horizontal, 9)
        .frame(height: 24)
        .foregroundStyle(highlighted ? Color.black.opacity(0.8) : Color.white)
        .background(.white.opacity(highlighted ? 0.95 : (active ? 0.22 : 0.1)), in: Capsule())
        .opacity(active ? 1 : 0.75)
    }
}

/// Shown over the hero while the baseline is being recorded.
private struct CalibrationCountdown: View {
    let step: AppModel.CalibrationStep
    let progress: Double
    var standing = false

    private var symbol: String {
        switch step {
        case .tall: "scope"
        case .neutral: "arrow.up.to.line"
        case .slouch: "arrow.down.to.line"
        }
    }

    private var title: String {
        switch step {
        case .tall: standing ? "1. Stand tall" : "1. Sit tall"
        case .neutral: "2. Look straight ahead"
        case .slouch: "3. Now slouch"
        }
    }

    private var detail: String {
        switch step {
        case .tall: "The way you want to work. Hold still"
        case .neutral: "Chin level, eyes on the horizon"
        case .slouch: "Your usual slump. This sets your limits"
        }
    }

    var body: some View {
        VStack(spacing: 10) {
            ZStack {
                Circle().stroke(.white.opacity(0.25), lineWidth: 6)
                Circle()
                    .trim(from: 0, to: min(max(progress, 0), 1))
                    .stroke(.white, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.linear(duration: 0.25), value: progress)
                Image(systemName: symbol)
                    .font(.system(size: 24, weight: .semibold))
            }
            .frame(width: 68, height: 68)

            VStack(spacing: 2) {
                Text(title)
                    .font(.system(size: 16, weight: .semibold))
                Text(detail)
                    .font(.system(size: 12))
                    .opacity(0.85)
            }
        }
        .foregroundStyle(.white)
        .shadow(color: .black.opacity(0.3), radius: 6, y: 1)
    }
}

// MARK: - Sensor wording, shared with Settings

extension AppModel {
    var cameraSummary: (text: String, healthy: Bool) {
        guard cameraEnabled else { return ("Camera off", false) }
        switch cameraState {
        case .off: return (paused ? "Camera paused" : "Camera off", false)
        case .starting: return ("Starting…", false)
        case .running: return hasFace ? ("Sees you", true) : ("No face in view", false)
        case .denied: return ("No camera access", false)
        case .unavailable: return ("No camera", false)
        }
    }

    var airpodsSummary: (text: String, healthy: Bool) {
        guard airpodsEnabled else { return ("AirPods off", false) }
        switch headphoneState {
        case .off: return (paused ? "AirPods paused" : "AirPods off", false)
        case .unsupported: return ("Not supported", false)
        case .denied: return ("No motion access", false)
        case .waiting: return ("Not in your ears", false)
        case .connected:
            if airpodsOffHead { return ("Off your head", false) }
            return hasHead ? ("Tracking head", true) : ("Not in your ears", false)
        }
    }
}

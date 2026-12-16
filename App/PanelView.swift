import PostureCore
import SwiftUI

/// The panel under the menu bar icon: what is happening now on the left, the day on the right.
struct PanelView: View {
    @EnvironmentObject private var model: AppModel
    @State private var showingSettings: Bool

    init(showingSettings: Bool = false) {
        _showingSettings = State(initialValue: showingSettings)
    }

    var body: some View {
        Group {
            if showingSettings {
                SettingsView { withAnimation(.snappy(duration: 0.22)) { showingSettings = false } }
                    .transition(.opacity)
            } else {
                main
                    .transition(.opacity)
            }
        }
        .padding(PanelLayout.padding)
        .frame(width: PanelLayout.width)
        .onAppear { model.panelOpened() }
        .onDisappear { model.panelClosed() }
    }

    private var main: some View {
        VStack(spacing: PanelLayout.gap) {
            toolbar

            if case .failed(let message) = model.calibration {
                Notice(symbol: "exclamationmark.triangle.fill", text: message, color: .red)
            } else if let notice = model.notice {
                Notice(symbol: "sparkles", text: notice, color: .accentColor)
                    .transition(.opacity)
            }

            HStack(alignment: .top, spacing: PanelLayout.gap) {
                now.frame(width: PanelLayout.column)
                day.frame(width: PanelLayout.column)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .animation(.easeInOut(duration: 0.25), value: model.notice)
    }

    // MARK: Columns

    private var now: some View {
        VStack(spacing: PanelLayout.gap) {
            HeroCard()

            if model.showPreview, model.cameraState == .running, !model.isCalibrating {
                CameraPreview(session: model.camera.session)
                    .frame(height: 180)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            }

            EyeCard(companion: model.companion)

            VStack(alignment: .leading, spacing: 11) {
                SectionLabel("Right now")
                let signals = signals
                if signals.isEmpty {
                    Text(noSignalsText)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Grid(horizontalSpacing: 18, verticalSpacing: 12) {
                        ForEach(Array(stride(from: 0, to: signals.count, by: 2)), id: \.self) { index in
                            GridRow {
                                SignalCell(signal: signals[index])
                                if index + 1 < signals.count {
                                    SignalCell(signal: signals[index + 1])
                                } else {
                                    Color.clear.frame(height: 1)
                                }
                            }
                        }
                    }
                }
            }
            // Tall enough for every reading, so the panel does not jump as sensors come and go.
            .frame(minHeight: 112, alignment: .topLeading)
            .card(fills: true)
        }
    }

    private var day: some View {
        VStack(spacing: PanelLayout.gap) {
            TodayCard()
            DayCounts(today: model.today)

            VStack(alignment: .leading, spacing: 9) {
                SectionLabel("Patterns")
                if model.insights.isEmpty {
                    Text("What your days have in common shows up here after a while")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    ForEach(Array(model.insights.prefix(4).enumerated()), id: \.offset) { _, insight in
                        InsightRow(insight: insight)
                    }
                }
            }
            .card()
        }
    }

    private var noSignalsText: String {
        switch model.status {
        case .paused: "Nothing is measured while paused"
        case .needsCalibration: "Your readings show here once you've calibrated"
        case .thinking: "Readings are back when your hand is gone"
        default: model.isCalibrating ? "Calibrating" : "Readings are back when you are"
        }
    }

    // MARK: Live signals

    private var signals: [Signal] {
        guard !model.isCalibrating, let assessment = model.assessment else { return [] }
        switch model.status {
        case .good, .slipping, .slouching: break
        default: return []
        }
        var rows: [Signal] = []
        if let pitch = assessment.headPitchDelta, let ratio = assessment.ratios[.headDown] {
            if let bend = model.neckFlexion {
                // Measured from looking straight ahead, so it is a real angle, not a drift.
                rows.append(Signal(id: "pitch", symbol: "airpods.pro", label: "Bend",
                                   value: Self.direction(-bend, unit: "°", positive: "up", negative: "down"), ratio: ratio))
            } else {
                rows.append(Signal(id: "pitch", symbol: "airpods.pro", label: "Head tilt",
                                   value: Self.direction(pitch, unit: "°", positive: "up", negative: "down"), ratio: ratio))
            }
        }
        if let roll = assessment.headRollDelta, let ratio = assessment.ratios[.headTilted] {
            rows.append(Signal(id: "roll", symbol: assessment.headPitchDelta == nil ? "web.camera" : "airpods.pro",
                               label: "Head lean", value: "\(Int(abs(roll).rounded()))°", ratio: ratio))
        }
        if let slump = assessment.slump, let ratio = assessment.ratios[.slumping] {
            rows.append(Signal(id: "slump", symbol: "web.camera", label: assessment.slumpIsBodyRelative ? "Neck" : "Height",
                               value: assessment.slumpIsBodyRelative
                                   ? Self.direction(-slump * 100, unit: "%", positive: "longer", negative: "shorter")
                                   : Self.direction(-slump * 100, unit: "%", positive: "higher", negative: "lower"),
                               ratio: ratio))
        }
        if let forward = assessment.headForward, let ratio = assessment.ratios[.headForward] {
            rows.append(Signal(id: "forward", symbol: "web.camera", label: "Head",
                               value: Self.direction(forward * 100, unit: "%", positive: "forward", negative: "back"), ratio: ratio))
        }
        if let lean = assessment.lean, let ratio = assessment.ratios[.leaningIn] {
            rows.append(Signal(id: "lean", symbol: "web.camera", label: "Distance",
                               value: Self.direction(lean * 100, unit: "%", positive: "closer", negative: "further"), ratio: ratio))
        }
        if let tilt = assessment.shoulderTiltDelta, let ratio = assessment.ratios[.shouldersUneven] {
            rows.append(Signal(id: "shoulders", symbol: "web.camera", label: "Shoulders",
                               value: "\(Int(abs(tilt).rounded()))°", ratio: ratio))
        }
        return rows
    }

    private static func direction(_ value: Double, unit: String, positive: String, negative: String) -> String {
        let rounded = Int(value.rounded())
        if rounded == 0 { return "0\(unit)" }
        return "\(abs(rounded))\(unit) \(rounded > 0 ? positive : negative)"
    }

    // MARK: Toolbar

    private var toolbar: some View {
        HStack(spacing: 8) {
            FixedSegments(title: "Desk", selection: $model.mode,
                          options: [(.sitting, "Sitting"), (.standing, "Standing")],
                          segmentWidth: 84, height: 34)
            .disabled(model.isCalibrating)
            .help("Each has its own baseline. Switch when you raise or lower your desk")

            Spacer(minLength: 8)

            StretchButton(companion: model.companion)

            Button {
                model.calibrate()
            } label: {
                Label(model.baseline == nil ? "Calibrate" : "Recalibrate", systemImage: "scope")
            }
            .buttonStyle(PillButtonStyle(prominent: model.baseline == nil || model.status == .needsCalibration))
            .disabled(model.isCalibrating)
            .help(calibratedHelp)

            Button {
                model.paused.toggle()
            } label: {
                Image(systemName: model.paused ? "play.fill" : "pause.fill")
                    .frame(width: 14)
            }
            .buttonStyle(PillButtonStyle(prominent: model.paused))
            .disabled(model.isCalibrating)
            .help(model.paused ? "Resume tracking" : "Pause tracking and turn the camera off")
            .accessibilityLabel(model.paused ? "Resume" : "Pause")

            Button {
                withAnimation(.snappy(duration: 0.22)) { showingSettings = true }
            } label: {
                Image(systemName: "gearshape.fill")
                    .frame(width: 14)
            }
            .buttonStyle(PillButtonStyle())
            .help("Settings")
            .accessibilityLabel("Settings")
        }
    }

    private var calibratedHelp: String {
        guard let date = model.calibratedAt else { return "Record how you sit when you sit well" }
        return "Last calibrated \(date.formatted(.relative(presentation: .named))). It keeps itself up to date after that."
    }
}

// MARK: - Pieces

private struct StretchButton: View {
    @ObservedObject var companion: Companion
    @ObservedObject var session: StretchSession

    init(companion: Companion) {
        self.companion = companion
        session = companion.stretch
    }

    var body: some View {
        Button {
            companion.startStretch()
        } label: {
            Label("Stretch", systemImage: "figure.flexibility")
        }
        .buttonStyle(PillButtonStyle())
        .disabled(session.isRunning)
        .help("One minute of guided neck stretches")
    }
}

/// What was done for the body today, in four numbers.
private struct DayCounts: View {
    let today: DayStats

    var body: some View {
        HStack(spacing: 0) {
            count("\(today.breaks)", "Breaks", "figure.walk")
            divider
            count("\(today.eyeBreaks)", "Eye rests", "eye")
            divider
            count("\(today.stretches)", "Stretches", "figure.flexibility")
            divider
            count(TodayCard.duration(today.focusSeconds), "Deep work", "moon.fill")
        }
        .card(padding: 10)
    }

    private var divider: some View { Divider().opacity(0.6).frame(height: 34) }

    private func count(_ value: String, _ label: String, _ symbol: String) -> some View {
        VStack(spacing: 2) {
            Text(value)
                .font(.system(size: 17, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Label(label, systemImage: symbol)
                .labelStyle(.titleOnly)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}

private struct Signal: Identifiable {
    let id: String
    let symbol: String
    let label: String
    let value: String
    /// Drift as a fraction of its limit.
    let ratio: Double
}

/// One measurement with a bar showing how close it is to its limit (the tick).
private struct SignalCell: View {
    let signal: Signal

    private static let scale = 1.5

    var body: some View {
        VStack(spacing: 5) {
            HStack(spacing: 5) {
                Image(systemName: signal.symbol)
                    .font(.system(size: 9))
                    .foregroundStyle(.tertiary)
                    .frame(width: 12)
                Text(signal.label)
                    .font(.system(size: 12))
                    .lineLimit(1)
                Spacer(minLength: 2)
                Text(signal.value)
                    .font(.system(size: 11))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.08))
                    Capsule()
                        .fill(Quality.color(ratio: signal.ratio).gradient)
                        .frame(width: max(5, geometry.size.width * min(signal.ratio, Self.scale) / Self.scale))
                        .animation(.easeOut(duration: 0.25), value: signal.ratio)
                    Capsule()
                        .fill(Color.primary.opacity(0.45))
                        .frame(width: 2, height: 8)
                        .offset(x: geometry.size.width / Self.scale - 1)
                }
                .frame(height: geometry.size.height)
            }
            .frame(height: 4)
        }
        .accessibilityElement()
        .accessibilityLabel("\(signal.label): \(signal.value)")
    }
}

private struct InsightRow: View {
    let insight: Insight

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(color)
                .frame(width: 14)
            Text(insight.text)
                .font(.system(size: 11.5))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var symbol: String {
        switch insight.kind {
        case .trend(let up): up ? "arrow.up.right" : "arrow.down.right"
        case .worstHour: "clock"
        case .topIssue: "exclamationmark.circle"
        case .longestSit: "chair"
        case .neckStrain: "angle"
        case .screenHeight: "display"
        case .tension: "waveform.path.ecg"
        case .eyes: "eye"
        }
    }

    private var color: Color {
        switch insight.kind {
        case .trend(let up): up ? .green : .orange
        case .screenHeight, .neckStrain, .tension: .orange
        default: .secondary
        }
    }
}

private struct Notice: View {
    let symbol: String
    let text: String
    let color: Color

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 11))
                .foregroundStyle(color)
            Text(text)
                .font(.system(size: 11.5))
                .fixedSize(horizontal: false, vertical: true)
        }
        .card(padding: 10)
    }
}

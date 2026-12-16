import PostureCore
import SwiftUI

/// The second page of the panel, behind the gear: tracking on the left, everything else on the right.
struct SettingsView: View {
    @EnvironmentObject private var model: AppModel
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Button(action: close) {
                    Image(systemName: "chevron.left")
                        .frame(width: 12)
                }
                .buttonStyle(PillButtonStyle())
                .keyboardShortcut(.cancelAction)
                .accessibilityLabel("Back")
                Text("Settings")
                    .font(.system(size: 16, weight: .semibold))
                Spacer()
                Text("Camera frames are analysed on this Mac and never saved")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Button("Quit") { NSApp.terminate(nil) }
                    .buttonStyle(PillButtonStyle())
            }

            HStack(alignment: .top, spacing: PanelLayout.gap) {
                tracking.frame(width: PanelLayout.column)
                FeatureSettings(companion: model.companion, doNotDisturb: model.companion.doNotDisturb)
                    .frame(width: PanelLayout.column)
            }
        }
    }

    private var tracking: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionLabel("Sensors").padding(.top, 2).padding(.leading, 4)
            VStack(spacing: 0) {
                SensorRow(symbol: "web.camera", name: "Camera", state: model.cameraSummary.text,
                          healthy: model.cameraSummary.healthy,
                          settingsPane: model.cameraState == .denied ? "Privacy_Camera" : nil,
                          isOn: $model.cameraEnabled)
                RowDivider()
                Row("Show the camera in the panel") {
                    Toggle("Show the camera in the panel", isOn: $model.showPreview).smallSwitch()
                }
                .disabled(!model.cameraEnabled)
                RowDivider()
                SensorRow(symbol: "airpods.pro", name: "AirPods", state: model.airpodsSummary.text,
                          healthy: model.airpodsSummary.healthy,
                          settingsPane: model.headphoneState == .denied ? "Privacy_Motion" : nil,
                          isOn: $model.airpodsEnabled)
            }
            .card(padding: 0)

            SectionLabel("Nudges").padding(.top, 2).padding(.leading, 4)
            VStack(spacing: 0) {
                Row("Sensitivity") {
                    FixedSegments(title: "Sensitivity", selection: $model.sensitivity,
                                  options: Sensitivity.allCases.map { ($0, $0.label) }, segmentWidth: 68)
                }
                RowDivider()
                Row("Nudge after") {
                    Picker("Nudge after", selection: $model.nudgeDelay) {
                        ForEach(AppModel.nudgeDelayChoices, id: \.self) { Text("\(Int($0)) seconds").tag($0) }
                    }
                    .labelsHidden()
                    .frame(width: 150, alignment: .trailing)
                }
                RowDivider()
                Row("Sound") {
                    Picker("Sound", selection: $model.soundName) {
                        ForEach(Nudger.sounds, id: \.self) { Text($0).tag($0) }
                    }
                    .labelsHidden()
                    .frame(width: 120, alignment: .trailing)
                    .disabled(!model.soundEnabled)
                    Button {
                        Nudger.play(model.soundName)
                    } label: {
                        Image(systemName: "play.fill")
                    }
                    .help("Play the nudge sound")
                    .disabled(!model.soundEnabled)
                    Toggle("Sound", isOn: $model.soundEnabled).smallSwitch()
                }
                RowDivider()
                Row("Stand-up reminder") {
                    Picker("Stand-up reminder", selection: $model.standReminderMinutes) {
                        ForEach(AppModel.standReminderChoices, id: \.self) { minutes in
                            Text(minutes == 0 ? "Off" : "After \(minutes) minutes").tag(minutes)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 150, alignment: .trailing)
                }
                RowDivider()
                Row("Glow on the screen edges") {
                    Button {
                        NudgeOverlay.shared.flash(.posture)
                    } label: {
                        Image(systemName: "play.fill")
                    }
                    .help("Show the glow")
                    .disabled(!model.screenGlow)
                    Toggle("Glow on the screen edges", isOn: $model.screenGlow).smallSwitch()
                }
            }
            .card(padding: 0)

            SectionLabel("General").padding(.top, 2).padding(.leading, 4)
            VStack(spacing: 0) {
                Row("Launch at login") {
                    Toggle("Launch at login", isOn: Binding(get: { model.launchAtLogin }, set: { model.launchAtLogin = $0 }))
                        .smallSwitch()
                }
            }
            .card(padding: 0)
        }
    }
}

/// Switches for everything that is not about judging posture.
private struct FeatureSettings: View {
    @ObservedObject var companion: Companion
    @ObservedObject var doNotDisturb: DoNotDisturb

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionLabel("Body").padding(.top, 2).padding(.leading, 4)
            VStack(spacing: 0) {
                FeatureRow("Eye care", "Blink count, and a rest every 20 minutes", isOn: $companion.eyeCare)
                RowDivider()
                FeatureRow("Blur while slouching", "Sharp again as soon as you sit up", isOn: $companion.blurEnabled)
                RowDivider()
                FeatureRow("Warn before a slouch", "Learns when you usually sink", isOn: $companion.predictEnabled)
                RowDivider()
                FeatureRow("Stretch breaks", "Offered with the stand-up reminder", isOn: $companion.stretchEnabled)
                RowDivider()
                FeatureRow("Tension radar", "Hands on your face, app by app", isOn: $companion.tensionEnabled)
            }
            .card(padding: 0)

            SectionLabel("Mac").padding(.top, 2).padding(.leading, 4)
            VStack(spacing: 0) {
                FeatureRow("Lock when I leave", "After 20 seconds, with a 10-second warning", isOn: $companion.lockEnabled)
                RowDivider()
                FeatureRow("Pause music when locking", "Spotify and Music", isOn: $companion.musicEnabled)
                    .disabled(!companion.lockEnabled)
                RowDivider()
                FeatureRow("Protect deep work", "Nudges wait after 10 steady minutes", isOn: $companion.focusEnabled)
                RowDivider()
                Row("Do Not Disturb in deep work") {
                    if doNotDisturb.isInstalled {
                        Text("Ready").font(.system(size: 12)).foregroundStyle(.secondary)
                    } else {
                        Button("Add…") { doNotDisturb.install() }
                            .controlSize(.small)
                            .help("Opens two shortcuts. Click Add Shortcut on each")
                    }
                }
                .disabled(!companion.focusEnabled)
            }
            .card(padding: 0)
        }
        .onAppear { doNotDisturb.refresh() }
    }
}

private struct FeatureRow: View {
    let title: String
    let detail: String
    @Binding var isOn: Bool

    init(_ title: String, _ detail: String, isOn: Binding<Bool>) {
        self.title = title
        self.detail = detail
        _isOn = isOn
    }

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 13))
                Text(detail)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            Toggle(title, isOn: $isOn).smallSwitch()
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 46)
    }
}

// MARK: - Pieces

private struct Row<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.system(size: 13))
            Spacer(minLength: 4)
            content
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 40)
    }
}

private struct RowDivider: View {
    var body: some View {
        Divider().opacity(0.6).padding(.leading, 12)
    }
}

private struct SensorRow: View {
    let symbol: String
    let name: String
    let state: String
    let healthy: Bool
    let settingsPane: String?
    @Binding var isOn: Bool

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 13))
                .foregroundStyle(healthy ? Color.green : Color.secondary)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 0) {
                Text(name)
                    .font(.system(size: 13))
                Text(state)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if let settingsPane {
                Button("Allow…") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(settingsPane)") {
                        NSWorkspace.shared.open(url)
                    }
                }
                .controlSize(.small)
            }
            Toggle(name, isOn: $isOn).smallSwitch()
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 46)
    }
}

private extension Toggle {
    func smallSwitch() -> some View {
        toggleStyle(.switch)
            .controlSize(.small)
            .labelsHidden()
    }
}

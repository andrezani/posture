import PostureCore
import SwiftUI

/// Blinks against the usual, how long until the next rest, and whether nudges are waiting.
struct EyeCard: View {
    @ObservedObject var companion: Companion

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 10) {
                Image(systemName: companion.eyeCare ? "eye" : "eye.slash")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(color)
                    .frame(width: 22)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.system(size: 12.5, weight: .medium))
                        .monospacedDigit()
                    Text(detail)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                if companion.eyeCare, let minutes = companion.minutesToEyeBreak {
                    VStack(alignment: .trailing, spacing: 5) {
                        Text(minutes == 0 ? "Rest due" : "Rest in \(minutes) min")
                            .font(.system(size: 11))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                        ProgressView(value: 1 - Double(min(minutes, 20)) / 20)
                            .progressViewStyle(.linear)
                            .tint(.teal)
                            .frame(width: 92)
                    }
                }
            }
            if companion.isDeepWork || companion.isInCall {
                Divider().opacity(0.6)
                Label(companion.isInCall ? "In a call. Nudges wait until it's over" : "Deep work. Nudges wait until you surface",
                      systemImage: companion.isInCall ? "phone.fill" : "moon.fill")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }
        }
        .card()
    }

    private var staring: Bool {
        guard let now = companion.blinksPerMinute, let usual = companion.usualBlinks, usual >= 4 else { return false }
        return Double(now) < Double(usual) * 0.6
    }

    private var color: Color { companion.blinksPerMinute == nil ? .secondary : (staring ? .orange : .teal) }

    private var title: String {
        guard companion.eyeCare else { return "Eye care is off" }
        guard let now = companion.blinksPerMinute else { return "Counting your blinks" }
        return "\(now) blinks a minute"
    }

    private var detail: String {
        guard companion.eyeCare else { return "Turn it on in Settings" }
        guard companion.blinksPerMinute != nil else { return "Ready in a minute or two" }
        guard let usual = companion.usualBlinks else { return "Still learning your usual" }
        return staring ? "You usually do \(usual)" : "Normal for you"
    }
}

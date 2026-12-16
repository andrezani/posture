import SwiftUI

extension Color {
    init(hex: UInt32) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255
        )
    }
}

/// The mood of the panel, driven by posture.
enum Tone: Equatable {
    case good, warn, bad, idle, setup

    init(status: AppModel.Status, calibrating: Bool) {
        if calibrating {
            self = .setup
            return
        }
        switch status {
        case .good: self = .good
        case .slipping: self = .warn
        case .slouching: self = .bad
        case .needsCalibration: self = .setup
        case .paused, .away, .thinking: self = .idle
        }
    }

    /// Start and end of the hero gradient, plus a lighter glow for the top corner.
    var gradient: (start: Color, end: Color, glow: Color) {
        switch self {
        case .good: (Color(hex: 0x16A34A), Color(hex: 0x065F46), Color(hex: 0x6EE7B7))
        case .warn: (Color(hex: 0xD97706), Color(hex: 0x9A3412), Color(hex: 0xFCD34D))
        case .bad: (Color(hex: 0xE11D48), Color(hex: 0x8F1D1D), Color(hex: 0xFDA4AF))
        case .idle: (Color(hex: 0x5B6B82), Color(hex: 0x2E3A4D), Color(hex: 0xA8B5C8))
        case .setup: (Color(hex: 0x2F74E8), Color(hex: 0x1E3A8A), Color(hex: 0x93C5FD))
        }
    }
}

enum Quality {
    /// Colour for a share of time spent upright.
    static func color(uprightFraction: Double) -> Color {
        uprightFraction >= 0.8 ? .green : (uprightFraction >= 0.6 ? .orange : .red)
    }

    /// Colour for a drift measured against its limit (1 = at the limit).
    static func color(ratio: Double) -> Color {
        ratio >= 1 ? .red : (ratio >= 0.7 ? .orange : .green)
    }
}

/// The soft rounded panel sections sit on.
struct Card: ViewModifier {
    var padding: CGFloat = 12
    /// Takes all the height there is, so the last cards of two columns end level.
    var fills = false

    func body(content: Content) -> some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, maxHeight: fills ? .infinity : nil, alignment: .topLeading)
            .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

extension View {
    func card(padding: CGFloat = 12, fills: Bool = false) -> some View { modifier(Card(padding: padding, fills: fills)) }
}

/// Small uppercase heading above a section.
struct SectionLabel: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text.uppercased())
            .font(.system(size: 10, weight: .semibold))
            .kerning(0.6)
            .foregroundStyle(.secondary)
    }
}

/// Sizes shared by the panel and the settings page.
enum PanelLayout {
    static let width: CGFloat = 716
    static let padding: CGFloat = 14
    static let gap: CGFloat = 10
    static let column: CGFloat = (width - 2 * padding - gap) / 2
}

/// A switcher whose segments never change width. The system one is measured again on every redraw,
/// and the panel redraws with each live reading.
struct FixedSegments<Value: Hashable>: View {
    let title: String
    @Binding var selection: Value
    let options: [(value: Value, label: String)]
    let segmentWidth: CGFloat
    var height: CGFloat = 24
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options, id: \.value) { option in
                let selected = option.value == selection
                Button {
                    selection = option.value
                } label: {
                    Text(option.label)
                        .font(.system(size: 12.5, weight: .medium))
                        .lineLimit(1)
                        .foregroundStyle(selected ? Color.white : Color.primary)
                        .frame(width: segmentWidth, height: height)
                        .background(selected ? Color.accentColor : .clear, in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .background(Color.primary.opacity(0.09), in: Capsule())
        .frame(width: segmentWidth * CGFloat(options.count), height: height)
        .opacity(isEnabled ? 1 : 0.45)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }
}

/// Solid high-contrast pill for the main action, quiet pill for the rest.
struct PillButtonStyle: ButtonStyle {
    var prominent = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .padding(.horizontal, 14)
            .frame(height: 34)
            .foregroundStyle(prominent ? Color(nsColor: .windowBackgroundColor) : Color.primary)
            .background(
                prominent ? Color.primary.opacity(configuration.isPressed ? 0.7 : 0.92)
                          : Color.primary.opacity(configuration.isPressed ? 0.16 : 0.09),
                in: Capsule()
            )
            .opacity(isEnabled ? 1 : 0.45)
            .contentShape(Capsule())
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

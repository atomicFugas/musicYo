import SwiftUI

enum PlayerMotion {
    static let feedback = Animation.smooth(duration: 0.18)
    static let transition = Animation.smooth(duration: 0.28)
    static let selection = Animation.smooth(duration: 0.32)
}

struct SliderTravel {
    let length: CGFloat
    let inset: CGFloat

    var span: CGFloat { max(0, length - 2 * inset) }

    func coordinate(at fraction: Double) -> CGFloat {
        inset + span * min(1, max(0, fraction))
    }

    func fraction(at coordinate: CGFloat) -> Double {
        guard span > 0 else { return 0 }
        return min(1, max(0, (coordinate - inset) / span))
    }
}

struct PlayerPressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.94 : 1)
            .opacity(configuration.isPressed ? 0.78 : 1)
            .animation(reduceMotion ? nil : PlayerMotion.feedback, value: configuration.isPressed)
    }
}

struct SliderReadout: View {
    let label: String

    var body: some View {
        Text(label)
            .font(.caption.monospacedDigit().weight(.semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(.regularMaterial, in: .capsule)
            .overlay { Capsule().strokeBorder(.primary.opacity(0.12), lineWidth: 1) }
            .shadow(color: .black.opacity(0.2), radius: 5, y: 2)
            .fixedSize()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

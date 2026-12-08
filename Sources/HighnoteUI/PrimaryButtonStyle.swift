import HighnoteCore
import SwiftUI

/// The screen's one primary action: a white semibold label on a filled Action rounded rectangle. It is drawn here
/// rather than by the system's prominent style so it looks the same active or inactive. The system focus ring stays.
struct PrimaryButtonStyle: ButtonStyle {
    enum Size { case regular, large }

    var size = Size.regular
    @Environment(\.isEnabled) private var isEnabled

    private var radius: CGFloat { size == .large ? 10 : 8 }

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: size == .large ? 17 : 13, weight: .semibold))
            .foregroundStyle(Color(Palette.white))
            .padding(.horizontal, size == .large ? Spacing.l : Spacing.s)
            .frame(minWidth: size == .large ? 200 : nil, minHeight: size == .large ? 44 : 28)
            .background(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(Color(configuration.isPressed ? Palette.actionPressed : Palette.action))
            )
            .contentShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            // A disabled button keeps its shape and label, dimmed.
            .opacity(isEnabled ? 1 : 0.45)
    }
}

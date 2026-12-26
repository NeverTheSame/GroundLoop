import SwiftUI

enum PanelStyle {
    static let width: CGFloat = 372
    static let height: Double = 480

    static func canvas(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 0.065, green: 0.076, blue: 0.103)
                        : Color(red: 0.948, green: 0.957, blue: 0.974)
    }

    static func accent(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 0.32, green: 0.88, blue: 0.77)
                        : Color(red: 0, green: 0.45, blue: 0.39)
    }
}

struct PanelButtonStyle: ButtonStyle {
    @State private var hovering = false
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(hovering ? Color.primary : .secondary)
            .frame(minWidth: 28, minHeight: 28)
            .background(.primary.opacity(configuration.isPressed ? 0.13 : hovering ? 0.07 : 0),
                        in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
            .opacity(enabled ? 1 : 0.4)
            .onHover { hovering = $0 }
    }
}

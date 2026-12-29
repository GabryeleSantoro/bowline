import BowlineCore
import SwiftUI

extension Color {
    init(hex: UInt32) { self.init(nsColor: NSColor(hex: hex)) }
}

extension BarPalette {
    /// The field's corners on one line; it keeps them as it grows.
    var fieldRadius: CGFloat {
        switch shape {
        case .soft, .floating: 12
        case .pill: 14
        case .square: 3
        case .bare: 0
        case .solid: 8
        }
    }

    /// The mode menu's and the round button's outline.
    var controlShape: RoundedRectangle { RoundedRectangle(cornerRadius: shape == .square || shape == .bare ? 3 : 11) }
}

/// The box around the bar's field, in both modes. The bar holds 36 pt; a growing field goes up over the terminal.
struct BarField: ViewModifier {
    static let controlHeight: CGFloat = 22

    let palette: BarPalette
    let focused: Bool
    var danger = false
    /// The padding belongs to the field: a click there focuses it.
    let focus: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: palette.fieldRadius, style: .circular)  // the default curve breaks at half the height (pill)
        content
            .foregroundStyle(Color(hex: palette.text))
            .padding(.leading, palette.shape == .pill ? 12 : 9)
            .padding([.vertical, .trailing], 3)
            .fixedSize(horizontal: false, vertical: true)
            .background { shape.fill(Color(hex: palette.field)).shadow(color: .black.opacity(palette.shape == .floating ? 0.2 : 0), radius: 4, y: 1) }
            .overlay { border(shape).allowsHitTesting(false) }
            .contentShape(shape)
            .onTapGesture(perform: focus)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: focused)
            .padding(.bottom, 4)
    }

    @ViewBuilder private func border(_ shape: RoundedRectangle) -> some View {
        if danger {
            shape.strokeBorder(Color(hex: palette.danger), lineWidth: 1.5)
        } else if palette.shape == .square {
            Color(hex: palette.accent).frame(height: focused ? 2 : 1).frame(maxHeight: .infinity, alignment: .bottom)
        } else if palette.shape != .bare {
            shape.strokeBorder(focused ? Color(hex: palette.accent) : Color(hex: palette.text).opacity(0.22), lineWidth: focused ? 1.5 : 1)
        }
    }
}

/// What the bar's menus show: a system pop-up button would stay white or grey under every theme.
struct BarMenuLabel: View {
    let palette: BarPalette
    let title: String
    var icon: String?
    var danger = false

    var body: some View {
        let color = Color(hex: danger ? palette.danger : palette.text)
        HStack(spacing: 4) {
            if let icon { Image(systemName: icon) }
            Text(title)
            Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)).opacity(0.6)
        }
        .font(.callout.weight(.medium))
        .foregroundStyle(color)
        .padding(.horizontal, 8)
        .frame(height: BarField.controlHeight)
        .background(color.opacity(palette.shape == .bare ? 0 : 0.1), in: palette.controlShape)
        .contentShape(palette.controlShape)
    }
}

extension View {
    /// For a `Menu` whose label is a `BarMenuLabel`.
    func barMenu() -> some View { menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize() }
}

/// The bar's Send, Stop and Run.
struct BarButton: ButtonStyle {
    let palette: BarPalette
    let fill: UInt32
    let glyph: UInt32
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(Color(hex: enabled ? glyph : palette.secondary))
            .frame(width: BarField.controlHeight, height: BarField.controlHeight)
            .background(enabled ? Color(hex: fill) : Color(hex: palette.text).opacity(0.1), in: palette.controlShape)
            .contentShape(palette.controlShape)
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

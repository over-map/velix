import SwiftUI

struct VelixShadow: Sendable { let y: CGFloat; let blur: CGFloat; let opacity: Double }

struct VelixElevationSpec: Sendable {
    let shadow: VelixShadow?
    let border: Color?
}

/// Elevation: shadow in light mode, border (and shadow) in dark mode (velix-tokens.json → elevation).
struct VelixElevation: Sendable {
    let light: VelixElevationSpec?
    let dark: VelixElevationSpec?
}

private struct VelixElevationModifier<S: InsettableShape>: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    let elevation: VelixElevation
    let shape: S

    func body(content: Content) -> some View {
        let spec = scheme == .dark ? elevation.dark : elevation.light
        content
            .overlay {
                if let border = spec?.border { shape.strokeBorder(border, lineWidth: 1) }
            }
            // The shadow comes from the shape behind the content, so text, chips and buttons inside don't cast their own.
            .background {
                if let shadow = spec?.shadow {
                    shape.fill(Color.velix.surface)
                        .shadow(color: Color.velix.paletteAbyss.opacity(shadow.opacity), radius: shadow.blur / 2, y: shadow.y)
                }
            }
    }
}

extension View {
    func velixElevation(_ elevation: VelixElevation, in shape: some InsettableShape = RoundedRectangle(cornerRadius: CGFloat.velix.radius.card)) -> some View {
        modifier(VelixElevationModifier(elevation: elevation, shape: shape))
    }
}


extension EnvironmentValues {
    /// Inside a panel that draws the surface itself (landscape riding, 9 Dec): cards drop their own background and
    /// shadow.
    @Entry var velixInPanel = false
}

/// A card's surface and elevation, unless it sits in a panel (`velixInPanel`).
private struct CardSurface<S: InsettableShape>: ViewModifier {
    @Environment(\.velixInPanel) private var inPanel
    let elevation: VelixElevation
    let shape: S
    func body(content: Content) -> some View {
        if inPanel {
            content
        } else {
            content.background(Color.velix.surface, in: shape).velixElevation(elevation, in: shape)
        }
    }
}

extension View {
    func velixCardSurface(_ elevation: VelixElevation, in shape: some InsettableShape) -> some View {
        modifier(CardSurface(elevation: elevation, shape: shape))
    }
}

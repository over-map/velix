import SwiftUI

/// The riding screen's floating panels (turn chip, ETA pill, map controls; Filippo, 9 Dec): one radius, one inner
/// padding, inner corners concentric with the outer ones, one margin to the screen's edges.
enum RidingChrome {
    /// Every panel's corner radius.
    static let radius = CGFloat.velix.radius.sheet
    /// Every panel's inner padding, the same on all four sides.
    static let padding = CGFloat.velix.m
    /// Tiles and buttons inside a panel: concentric with its corners (24 − 16).
    static let innerRadius = radius - padding
    /// From the screen's edges (and between panels), where no notch, status bar or home indicator is in the way.
    static let margin: CGFloat = 12

    static var shape: RoundedRectangle { RoundedRectangle(cornerRadius: radius, style: .continuous) }
    static var innerShape: RoundedRectangle { RoundedRectangle(cornerRadius: innerRadius, style: .continuous) }
}

extension View {
    /// A riding panel's surface: the shared shape and elevation.
    func ridingPanel() -> some View {
        background(Color.velix.surface, in: RidingChrome.shape).velixElevation(VelixElevations.e1, in: RidingChrome.shape)
    }
}

extension EnvironmentValues {
    /// On the riding screen: cards (hazard, notices) take the riding panels' radius and padding.
    @Entry var ridingChrome = false
}

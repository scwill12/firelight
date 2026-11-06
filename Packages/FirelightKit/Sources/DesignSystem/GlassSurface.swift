import SwiftUI

/// Liquid Glass where the OS has it, a material where it doesn't.
///
/// iOS 26 introduced the glass effect; iOS 18 is the deployment floor, so every
/// glass surface needs a fallback that looks deliberate rather than broken.
/// `.ultraThinMaterial` is that fallback: same translucency idea, no specular
/// behaviour.
public extension View {
    @ViewBuilder
    func firelightGlass<S: Shape>(in shape: S) -> some View {
        #if os(iOS)
        if #available(iOS 26.0, *) {
            self.glassEffect(.regular, in: shape)
        } else {
            self.background(.ultraThinMaterial, in: shape)
        }
        #else
        self.background(.ultraThinMaterial, in: shape)
        #endif
    }

    func firelightGlass() -> some View {
        firelightGlass(in: RoundedRectangle(cornerRadius: Radius.medium, style: .continuous))
    }

    /// Paints Firelight's page colour behind the content.
    ///
    /// Worth stating plainly, because the app went a long time without it:
    /// `Palette.background` was defined and never drawn, so every screen ran
    /// on `systemGroupedBackground` and the warm palette existed only in the
    /// source. Applied once at the root; `scrollContentBackground` reaches
    /// the lists and forms below it so they sit on the page rather than
    /// cutting a grey hole in it.
    func firelightPage() -> some View {
        self
            .scrollContentBackground(.hidden)
            .background(Palette.background.ignoresSafeArea())
    }

    /// A card on the shelf: elevated surface, continuous corners, soft shadow.
    func firelightCard(cornerRadius: CGFloat = Radius.cover) -> some View {
        self
            .background(Palette.elevatedBackground, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .shadow(
                color: .black.opacity(Elevation.cardShadowOpacity),
                radius: Elevation.cardShadowRadius,
                x: 0,
                y: Elevation.cardShadowY
            )
    }
}

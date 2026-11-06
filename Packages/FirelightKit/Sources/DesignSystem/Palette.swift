import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// One colour, in both appearances.
///
/// Keeping the pair addressable is what lets `DesignSystemTests` check the
/// contrast of the palette the app actually ships. The test used to hold its
/// own copy of every value, which meant a palette change could lower the
/// contrast of a real pairing while the test went on checking the old one.
public struct ColorPair: Sendable, Hashable {
    public let name: String
    public let light: RGBColor
    public let dark: RGBColor

    public init(_ name: String, light: RGBColor, dark: RGBColor) {
        self.name = name
        self.light = light
        self.dark = dark
    }

    /// Resolves itself per appearance.
    public var color: Color { Palette.dynamic(light: light, dark: dark) }
}

/// Firelight's semantic colours.
///
/// Semantic, not literal: call sites ask for `.primaryText`, never for a hex
/// value, so dark mode, Increase Contrast and the cover tinting all have
/// exactly one place to change.
///
/// The warm end of the palette is the brand: an ember read against a near-black
/// page, which is also what reads best in a dark room with an audiobook on.
public enum Palette {
    /// The literal values. Everything below is derived from these, and the
    /// contrast test reads them directly.
    public enum Ink {
        // MARK: Brand

        /// A warm ember that stays legible on both page colours.
        public static let accent = ColorPair(
            "accent",
            light: RGBColor(r: 0.78, g: 0.33, b: 0.05),
            dark: RGBColor(r: 1.0, g: 0.60, b: 0.25)
        )

        /// Behind the launch screen and the player's dimmest state.
        public static let ember = ColorPair(
            "ember",
            light: RGBColor(r: 0.62, g: 0.22, b: 0.04),
            dark: RGBColor(r: 0.85, g: 0.42, b: 0.12)
        )

        // MARK: Surfaces

        /// Parchment, not paper-white. A library of book covers sits on this
        /// all day, and a neutral grey behind warm artwork reads as a system
        /// dialog rather than as a shelf.
        public static let background = ColorPair(
            "background",
            light: RGBColor(r: 0.957, g: 0.933, b: 0.886),
            dark: RGBColor(r: 0.06, g: 0.06, b: 0.07)
        )

        /// Cards, sheets and shelves sitting on `background`. Warmed a shade
        /// off pure white so it reads as a page lifted off the parchment
        /// rather than as a hole cut in it.
        public static let elevatedBackground = ColorPair(
            "elevatedBackground",
            light: RGBColor(r: 1.0, g: 0.992, b: 0.976),
            dark: RGBColor(r: 0.11, g: 0.11, b: 0.12)
        )

        public static let separator = ColorPair(
            "separator",
            light: RGBColor(r: 0.0, g: 0.0, b: 0.0, a: 0.10),
            dark: RGBColor(r: 1.0, g: 1.0, b: 1.0, a: 0.12)
        )

        // MARK: Text

        public static let primaryText = ColorPair(
            "primaryText",
            light: RGBColor(r: 0.10, g: 0.09, b: 0.08),
            dark: RGBColor(r: 0.96, g: 0.95, b: 0.93)
        )

        public static let secondaryText = ColorPair(
            "secondaryText",
            light: RGBColor(r: 0.36, g: 0.34, b: 0.32),
            dark: RGBColor(r: 0.70, g: 0.68, b: 0.66)
        )

        public static let destructive = ColorPair(
            "destructive",
            light: RGBColor(r: 0.72, g: 0.13, b: 0.10),
            dark: RGBColor(r: 1.0, g: 0.42, b: 0.37)
        )

        /// Reserved for "you are offline" and other non-error notices.
        public static let notice = ColorPair(
            "notice",
            light: RGBColor(r: 0.45, g: 0.38, b: 0.10),
            dark: RGBColor(r: 0.95, g: 0.82, b: 0.40)
        )

        /// Every pairing drawn as body text on `background`. The contrast
        /// test walks this; a new text colour belongs in it.
        public static let textOnBackground: [ColorPair] = [
            primaryText, secondaryText, destructive, notice,
        ]

        /// The accent is a tint and a heading colour, never body text: at
        /// body size it clears AA for large text and not for small, in both
        /// appearances, and darkening it far enough to pass would cost the
        /// ember. Use `primaryText` for anything set in body copy.
        public static let largeTextOnBackground: [ColorPair] = [accent]
    }

    // MARK: - Brand

    public static let accent = Ink.accent.color
    public static let ember = Ink.ember.color

    // MARK: - Surfaces

    public static let background = Ink.background.color
    public static let elevatedBackground = Ink.elevatedBackground.color
    public static let separator = Ink.separator.color

    // MARK: - Text

    public static let primaryText = Ink.primaryText.color
    public static let secondaryText = Ink.secondaryText.color
    public static let destructive = Ink.destructive.color
    public static let notice = Ink.notice.color

    // MARK: - Resolution

    /// Builds a colour that resolves itself per appearance.
    ///
    /// watchOS has no light appearance and no `UIColor(dynamicProvider:)`, so
    /// the dark value is used there directly.
    static func dynamic(light: RGBColor, dark: RGBColor) -> Color {
        #if os(iOS) || targetEnvironment(macCatalyst)
        return Color(UIColor { traits in
            traits.userInterfaceStyle == .dark ? dark.uiColor : light.uiColor
        })
        #else
        return dark.color
        #endif
    }
}

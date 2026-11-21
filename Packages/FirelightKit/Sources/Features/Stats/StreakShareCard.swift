import DesignSystem
import ReaderKit
import SwiftUI

/// The streak as a picture to send to someone: the fire, the days, the name.
///
/// Drawn in Fireside's own colours whatever the phone's appearance, because it
/// leaves the app and has to look the same wherever it lands. It carries no
/// book titles and nothing about the server, only the number and the app.
struct StreakShareCard: View {
    let days: Int

    /// Points. Rendered at three times this, so it is sharp on any screen.
    static let size = CGSize(width: 320, height: 400)

    private var stage: FireStage { FireStage(streakDays: days) }

    private var background: Color {
        let colors = ReaderTheme.fireside.colors
        return Color(.sRGB, red: colors?.background.r ?? 0, green: colors?.background.g ?? 0, blue: colors?.background.b ?? 0)
    }

    private var text: Color {
        let colors = ReaderTheme.fireside.colors
        return Color(.sRGB, red: colors?.text.r ?? 1, green: colors?.text.g ?? 1, blue: colors?.text.b ?? 1)
    }

    var body: some View {
        VStack(spacing: Spacing.l) {
            Spacer(minLength: 0)
            FireView(stage: stage, size: Spacing.xxxl * 2, isAnimated: false)
            VStack(spacing: Spacing.s) {
                Text(verbatim: "\(days)")
                    .font(.system(size: 72, weight: .bold, design: .serif))
                    .foregroundStyle(text)
                Text(L("days in a row"))
                    .font(Typography.itemSubtitle)
                    .foregroundStyle(text.opacity(0.75))
                Text(verbatim: StreakFireSection.title(for: stage))
                    .font(Typography.detailTitle)
                    .foregroundStyle(Palette.ember)
                    .multilineTextAlignment(.center)
            }
            Spacer(minLength: 0)
            Text(verbatim: "Firelight")
                .font(Typography.caption)
                .tracking(2)
                .textCase(.uppercase)
                .foregroundStyle(text.opacity(0.6))
        }
        .padding(Spacing.xl)
        .frame(width: Self.size.width, height: Self.size.height)
        .background(background)
        .environment(\.colorScheme, .dark)
    }

    /// The card as an image, or nil if the renderer cannot make one.
    @MainActor
    static func image(days: Int) -> Image? {
        let renderer = ImageRenderer(content: StreakShareCard(days: days))
        renderer.scale = 3
        return renderer.uiImage.map(Image.init(uiImage:))
    }
}

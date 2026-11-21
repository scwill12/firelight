import SwiftUI

/// How big a listener's fire is, from the days in a row they have kept it lit.
///
/// The thresholds are the streak achievements' own (3, 7, 30 and 100 days), so
/// the picture and the badges never disagree about what a week is worth.
/// Pure, so it can be tested without a view.
public enum FireStage: Int, CaseIterable, Sendable, Comparable {
    /// No streak: the fire has gone to coals.
    case coals
    /// One or two days.
    case spark
    /// Three to six: lit, and staying lit.
    case lit
    /// A week up to a month.
    case steady
    /// A month up to a hundred days.
    case blazing
    /// A hundred days and more.
    case beacon

    public init(streakDays days: Int) {
        switch days {
        case ..<1: self = .coals
        case 1..<3: self = .spark
        case 3..<7: self = .lit
        case 7..<30: self = .steady
        case 30..<100: self = .blazing
        default: self = .beacon
        }
    }

    /// A fire burning down: full while there is most of the time left, then
    /// smaller, then a last spark, then coals. Used by the sleep timer.
    public init(fractionLeft: Double) {
        switch fractionLeft {
        case ..<0.0001: self = .coals
        case ..<0.34: self = .spark
        case ..<0.67: self = .lit
        default: self = .steady
        }
    }

    /// A fire being fed: coals before anything is done, growing as a goal is
    /// worked towards, and blazing once it is met. Used by the daily goal.
    public init(fractionFed: Double) {
        if fractionFed >= 1 {
            self = .blazing
        } else {
            self.init(fractionLeft: fractionFed)
        }
    }

    public static func < (lhs: FireStage, rhs: FireStage) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    /// The fewest days in a row that make this stage.
    public var minimumDays: Int {
        switch self {
        case .coals: 0
        case .spark: 1
        case .lit: 3
        case .steady: 7
        case .blazing: 30
        case .beacon: 100
        }
    }

    /// The stage after this one; nil for the last.
    public var next: FireStage? {
        FireStage(rawValue: rawValue + 1)
    }

    /// Days still to go until the next stage, or nil at the top.
    public func daysToNext(from days: Int) -> Int? {
        next.map { max($0.minimumDays - max(days, 0), 0) }
    }

    /// Each flame's height as a share of the fire's height, left to right.
    /// Empty for coals, which are drawn as a single dim flame instead.
    public var flames: [Double] {
        switch self {
        case .coals: []
        case .spark: [0.45]
        case .lit: [0.7]
        case .steady: [0.5, 1.0, 0.55]
        case .blazing: [0.65, 1.0, 0.8]
        case .beacon: [0.55, 0.85, 1.0, 0.8, 0.6]
        }
    }

    /// How strong the glow behind the flames is, 0...1.
    public var glow: Double {
        switch self {
        case .coals: 0
        case .spark: 0.2
        case .lit: 0.35
        case .steady: 0.5
        case .blazing: 0.7
        case .beacon: 0.9
        }
    }
}

/// A small fire that grows with `FireStage`.
///
/// Drawn from SF Symbols so it follows Dynamic Type through `size`, takes the
/// palette's ember colour in both appearances, and needs no artwork. It
/// flickers unless Reduce Motion is on or the caller asks for it still (a
/// widget cannot animate).
public struct FireView: View {
    private let stage: FireStage
    private let size: CGFloat
    private let isAnimated: Bool
    private let isBanked: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isFlickering = false

    /// `isBanked` is a fire that is still alight but not being fed: dimmer and
    /// still, like coals under ash, until the next day's listening.
    public init(stage: FireStage, size: CGFloat, isAnimated: Bool = true, isBanked: Bool = false) {
        self.stage = stage
        self.size = size
        self.isAnimated = isAnimated
        self.isBanked = isBanked
    }

    public var body: some View {
        ZStack(alignment: .bottom) {
            if stage.glow > 0 {
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [Palette.accent.opacity(stage.glow * 0.55), .clear],
                            center: .center,
                            startRadius: 0,
                            endRadius: size * 0.9
                        )
                    )
                    .frame(width: size * 2, height: size * 2)
                    .offset(y: size * 0.35)
                    .scaleEffect(shouldFlicker && isFlickering ? 1.06 : 1)
            }

            if stage.flames.isEmpty {
                // Coals: the shape of a fire with nothing burning in it.
                Image(systemName: "flame")
                    .font(.system(size: size * 0.5))
                    .foregroundStyle(Palette.secondaryText.opacity(0.7))
            } else {
                HStack(alignment: .bottom, spacing: -size * 0.12) {
                    ForEach(Array(stage.flames.enumerated()), id: \.offset) { index, height in
                        Image(systemName: "flame.fill")
                            .font(.system(size: size * height))
                            .foregroundStyle(index.isMultiple(of: 2) ? Palette.ember : Palette.accent)
                            .scaleEffect(
                                x: 1,
                                y: shouldFlicker && isFlickering ? 1.0 + 0.05 * Double(index % 3 + 1) : 1,
                                anchor: .bottom
                            )
                            .animation(
                                flickerAnimation(offset: Double(index) * 0.17),
                                value: isFlickering
                            )
                    }
                }
            }
        }
        // Wide enough for the beacon's five flames, which are the widest.
        .frame(width: size * 2.9, height: size * 1.4, alignment: .bottom)
        .opacity(isBanked ? 0.55 : 1)
        .accessibilityHidden(true)
        .onAppear { if shouldFlicker { isFlickering = true } }
    }

    private var shouldFlicker: Bool {
        isAnimated && !reduceMotion && !isBanked && stage != .coals
    }

    private func flickerAnimation(offset: Double) -> Animation? {
        guard shouldFlicker else { return nil }
        return .easeInOut(duration: 0.9 + offset).repeatForever(autoreverses: true)
    }
}

/// When a fire has grown enough to mark.
///
/// Pure: whether to celebrate depends only on the streak now and the stage
/// that was last celebrated, so the rule is a test instead of a wait for day
/// thirty. Only the stages from `lit` up are marked, which are the 3, 7, 30
/// and 100-day streaks the achievements are named for.
public enum FireMilestone {
    /// What to do on seeing a streak of `days`: `celebrate` is the stage to
    /// mark, if any, and `remember` is what to store as the last stage seen.
    /// A streak that was lost drops `remember`, so growing it again is
    /// marked again.
    public static func check(
        streakDays days: Int,
        lastSeen: FireStage
    ) -> (celebrate: FireStage?, remember: FireStage) {
        let current = FireStage(streakDays: days)
        let celebrate = current > lastSeen && current >= .lit ? current : nil
        return (celebrate, current)
    }
}

/// A handful of embers lifting off a fire, once.
///
/// Decorative and short. It is not drawn at all under Reduce Motion: the
/// caller says the fire has grown in words as well.
public struct EmberBurst: View {
    private let count = 14
    @State private var isFlying = false

    public init() {}

    public var body: some View {
        ZStack {
            ForEach(0..<count, id: \.self) { index in
                let spread = Double(index) / Double(count - 1)
                // A fan upwards, from left to right.
                let angle = Double.pi * (0.2 + 0.6 * spread)
                let reach = 70.0 + Double(index % 4) * 18
                Circle()
                    .fill(index.isMultiple(of: 2) ? Palette.accent : Palette.ember)
                    .frame(width: index.isMultiple(of: 3) ? Spacing.s : Spacing.xs)
                    .offset(
                        x: isFlying ? cos(angle) * reach : 0,
                        y: isFlying ? -sin(angle) * reach : 0
                    )
                    .opacity(isFlying ? 0 : 1)
            }
        }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
        .onAppear { withAnimation(.easeOut(duration: 1.6)) { isFlying = true } }
    }
}

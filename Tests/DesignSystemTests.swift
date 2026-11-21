import Testing
@testable import DesignSystem

@Suite("WCAG contrast")
struct WCAGTests {
    private let white = RGBColor(r: 1, g: 1, b: 1)
    private let black = RGBColor(r: 0, g: 0, b: 0)

    @Test("Matches the reference values from the WCAG definition")
    func knownRatios() {
        #expect(abs(WCAG.contrastRatio(black, white) - 21.0) < 0.01)
        #expect(abs(WCAG.contrastRatio(white, white) - 1.0) < 0.001)
        // #777777 on white is the canonical 4.48:1 near-miss.
        let grey = RGBColor(r: 0.4667, g: 0.4667, b: 0.4667)
        #expect(abs(WCAG.contrastRatio(grey, white) - 4.48) < 0.05)
    }

    @Test("AA is 4.5 for body text and 3.0 for large text")
    func aaThresholds() {
        let grey = RGBColor(r: 0.4667, g: 0.4667, b: 0.4667)
        #expect(!WCAG.meetsAA(foreground: grey, background: white))
        #expect(WCAG.meetsAA(foreground: grey, background: white, largeText: true))
    }

    @Test("Picks the more readable of black and white")
    func preferredForeground() {
        #expect(WCAG.preferredForeground(on: white) == black)
        #expect(WCAG.preferredForeground(on: black) == white)
        let ember = RGBColor(r: 0.85, g: 0.42, b: 0.12)
        #expect(WCAG.preferredForeground(on: ember) == black)
    }

    @Test("Adjusts a failing colour until it passes, which cover tinting depends on")
    func adjustment() {
        let background = RGBColor(r: 0.85, g: 0.42, b: 0.12) // a warm cover
        let brandOnTop = RGBColor(r: 1.0, g: 0.60, b: 0.25)
        #expect(!WCAG.meetsAA(foreground: brandOnTop, background: background))

        let fixed = WCAG.adjustedForAA(foreground: brandOnTop, background: background)
        #expect(WCAG.meetsAA(foreground: fixed, background: background))
    }

    @Test("A colour that already passes is left alone")
    func noUnnecessaryAdjustment() {
        let adjusted = WCAG.adjustedForAA(foreground: black, background: white)
        #expect(adjusted == black)
    }

    @Test("Every palette pairing the app ships meets AA in both appearances")
    func paletteMeetsAA() {
        // Read from the palette itself. This test used to hold its own copy
        // of every value, so warming the page colour would have left it
        // checking a background the app no longer draws.
        let page = Palette.Ink.background
        for ink in Palette.Ink.textOnBackground {
            #expect(
                WCAG.meetsAA(foreground: ink.light, background: page.light),
                "\(ink.name) fails AA on the light page"
            )
            #expect(
                WCAG.meetsAA(foreground: ink.dark, background: page.dark),
                "\(ink.name) fails AA on the dark page"
            )
        }
    }

    @Test("The accent clears AA for large text, which is all it is used for")
    func accentMeetsLargeTextAA() {
        let page = Palette.Ink.background
        for ink in Palette.Ink.largeTextOnBackground {
            #expect(
                WCAG.meetsAA(foreground: ink.light, background: page.light, largeText: true),
                "\(ink.name) fails large-text AA on the light page"
            )
            #expect(
                WCAG.meetsAA(foreground: ink.dark, background: page.dark, largeText: true),
                "\(ink.name) fails large-text AA on the dark page"
            )
        }
    }
}

@Suite("The streak fire")
struct FireStageTests {
    @Test("Days in a row pick the stage, on the achievements' own thresholds")
    func stageThresholds() {
        let expected: [(Int, FireStage)] = [
            (-3, .coals), (0, .coals), (1, .spark), (2, .spark), (3, .lit), (6, .lit),
            (7, .steady), (29, .steady), (30, .blazing), (99, .blazing), (100, .beacon), (5_000, .beacon),
        ]
        for (days, stage) in expected {
            #expect(FireStage(streakDays: days) == stage, "\(days) days")
        }
    }

    @Test("Every stage starts exactly where its minimum says")
    func minimumsAgree() {
        for stage in FireStage.allCases {
            #expect(FireStage(streakDays: stage.minimumDays) == stage)
            if stage.minimumDays > 0 {
                #expect(FireStage(streakDays: stage.minimumDays - 1) < stage)
            }
        }
    }

    @Test("Days to the next stage count down and stop at the top")
    func daysToNext() {
        #expect(FireStage.lit.daysToNext(from: 4) == 3)
        #expect(FireStage.spark.daysToNext(from: 1) == 2)
        #expect(FireStage.coals.daysToNext(from: 0) == 1)
        #expect(FireStage.beacon.daysToNext(from: 200) == nil)
    }

    @Test("A bigger fire has more flame and more glow")
    func fireGrows() {
        let stages = FireStage.allCases
        for (smaller, bigger) in zip(stages, stages.dropFirst()) {
            #expect(bigger.glow > smaller.glow)
            #expect(bigger.flames.count >= smaller.flames.count)
        }
        #expect(FireStage.coals.flames.isEmpty)
        #expect(FireStage.allCases.allSatisfy { $0.flames.allSatisfy { (0...1).contains($0) } })
    }
}

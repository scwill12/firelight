import Foundation
import PlaybackKit
import Testing
@testable import DesignSystem
@testable import Features
@testable import ReaderKit

@Suite("Sleep timer fire")
struct SleepFireTests {
    @Test("The fraction left runs from one to zero and is clamped")
    func fractionLeft() {
        #expect(SleepTimerCalculator.fractionLeft(remaining: nil, peak: 600) == nil)
        #expect(SleepTimerCalculator.fractionLeft(remaining: 600, peak: 600) == 1)
        #expect(SleepTimerCalculator.fractionLeft(remaining: 150, peak: 600) == 0.25)
        #expect(SleepTimerCalculator.fractionLeft(remaining: 0, peak: 600) == 0)
        #expect(SleepTimerCalculator.fractionLeft(remaining: 900, peak: 600) == 1)
        // Before the first tick there is no peak yet: a full fire, not a divide by zero.
        #expect(SleepTimerCalculator.fractionLeft(remaining: 10, peak: 0) == 1)
    }

    @Test("The fire burns down through its stages and ends in coals")
    func burnDown() {
        #expect(FireStage(fractionLeft: 1) == .steady)
        #expect(FireStage(fractionLeft: 0.67) == .steady)
        #expect(FireStage(fractionLeft: 0.5) == .lit)
        #expect(FireStage(fractionLeft: 0.2) == .spark)
        #expect(FireStage(fractionLeft: 0) == .coals)
    }

    @Test("The sleep tile shows a moon when off and a fire when running")
    func tileSymbol() {
        #expect(PlayerView.sleepSymbol(fractionLeft: nil) == "moon")
        #expect(PlayerView.sleepSymbol(fractionLeft: 1) == "flame.fill")
        #expect(PlayerView.sleepSymbol(fractionLeft: 0.34) == "flame.fill")
        #expect(PlayerView.sleepSymbol(fractionLeft: 0.1) == "flame")
    }
}

@Suite("Fire for goals and milestones")
struct FireGoalAndMilestoneTests {
    @Test("A goal feeds the fire: coals, growing, then blazing when met")
    func fed() {
        #expect(FireStage(fractionFed: 0) == .coals)
        #expect(FireStage(fractionFed: 0.4) == .lit)
        #expect(FireStage(fractionFed: 0.99) == .steady)
        #expect(FireStage(fractionFed: 1) == .blazing)
        #expect(FireStage(fractionFed: 1.5) == .blazing)
    }

    @Test("A milestone is marked once, when a stage from lit up is first reached")
    func marksOnce() {
        let first = FireMilestone.check(streakDays: 3, lastSeen: .spark)
        #expect(first.celebrate == .lit)
        #expect(first.remember == .lit)
        // Seen again the next day, the same stage is not marked twice.
        #expect(FireMilestone.check(streakDays: 4, lastSeen: first.remember).celebrate == nil)
        #expect(FireMilestone.check(streakDays: 7, lastSeen: .lit).celebrate == .steady)
    }

    @Test("A spark is remembered but not celebrated")
    func sparkQuiet() {
        let result = FireMilestone.check(streakDays: 1, lastSeen: .coals)
        #expect(result.celebrate == nil)
        #expect(result.remember == .spark)
    }

    @Test("A lost streak forgets, so growing it again is marked again")
    func lostStreak() {
        let lost = FireMilestone.check(streakDays: 0, lastSeen: .blazing)
        #expect(lost.celebrate == nil)
        #expect(lost.remember == .coals)
        #expect(FireMilestone.check(streakDays: 3, lastSeen: lost.remember).celebrate == .lit)
    }

    @Test("A fire that is alight but not yet fed today is banked, not dead")
    func banked() {
        #expect(StreakFireSection.isBanked(streak: 5, listenedToday: false))
        #expect(!StreakFireSection.isBanked(streak: 5, listenedToday: true))
        // No streak: nothing to bank.
        #expect(!StreakFireSection.isBanked(streak: 0, listenedToday: false))
    }
}

@MainActor
@Suite("Fireside reader theme")
struct FiresideThemeTests {
    @Test("Fireside is dark and warm: brown page, amber text")
    func colours() throws {
        let colors = try #require(ReaderTheme.fireside.colors)
        #expect(colors.background.r < 0.2)
        #expect(colors.text.r > colors.text.g && colors.text.g > colors.text.b)
        #expect(ReaderTheme.fireside.displayName == "Fireside")
    }

    @Test("Text on the Fireside page has enough contrast to read")
    func contrast() throws {
        let colors = try #require(ReaderTheme.fireside.colors)
        func luminance(_ c: (r: Double, g: Double, b: Double)) -> Double {
            func lin(_ v: Double) -> Double { v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
            return 0.2126 * lin(c.r) + 0.7152 * lin(c.g) + 0.0722 * lin(c.b)
        }
        let light = max(luminance(colors.text), luminance(colors.background))
        let dark = min(luminance(colors.text), luminance(colors.background))
        #expect((light + 0.05) / (dark + 0.05) >= 7, "AAA for body text")
    }

    @Test("The choice survives being saved")
    func roundTrip() throws {
        var settings = ReaderSettings.default
        settings.theme = .fireside
        let defaults = try #require(UserDefaults(suiteName: "fireside-\(UUID().uuidString)"))
        settings.save(to: defaults)
        #expect(ReaderSettings.load(from: defaults).theme == .fireside)
    }

    @Test("Readium is given Fireside's own colours; other themes leave them alone")
    func readiumColours() {
        var settings = ReaderSettings.default
        settings.theme = .fireside
        let fireside = EPUBReaderView.preferences(from: settings)
        #expect(fireside.backgroundColor != nil)
        #expect(fireside.textColor != nil)
        settings.theme = .sepia
        let sepia = EPUBReaderView.preferences(from: settings)
        #expect(sepia.backgroundColor == nil)
        #expect(sepia.textColor == nil)
    }
}

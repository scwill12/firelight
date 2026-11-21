import Foundation
import Observation
import PlaybackKit
import ReaderKit
import UIKit

/// The rules of winding down, apart from the screen they act on.
enum WindDownRules {
    /// Dim enough for a dark room, bright enough to still read a page.
    static let dimmedBrightness = 0.2
    /// How long the timer runs when winding down is switched on.
    static let timerMinutes = 30

    /// Never brighter than before: someone already reading at 10% keeps 10%.
    static func dimmed(from current: Double) -> Double {
        min(current, dimmedBrightness)
    }

    /// What brightness to put back when winding down ends, or nil to leave it.
    ///
    /// Only the level we set is ours to undo. If the listener has moved the
    /// slider since, or the system has already put it back, what is there now
    /// is their choice and is left alone.
    static func restoredBrightness(saved: Double, applied: Double, current: Double) -> Double? {
        abs(current - applied) <= 0.05 ? saved : nil
    }
}

/// Where the screen's brightness is read and set, so a test can stand in.
@MainActor
protocol BrightnessControlling {
    var brightness: Double { get set }
}

@MainActor
struct SystemBrightness: BrightnessControlling {
    private var screen: UIScreen? {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first?.screen
    }

    var brightness: Double {
        get { Double(screen?.brightness ?? 0.5) }
        nonmutating set { screen?.brightness = CGFloat(newValue) }
    }
}

/// One switch for the end of the day: a sleep timer, a dimmer screen, and the
/// reader on Fireside. All of it is put back when the timer ends, so winding
/// down never leaves a changed phone behind.
@MainActor
@Observable
final class WindDownController {
    private(set) var isActive = false

    @ObservationIgnored private var brightness: any BrightnessControlling
    @ObservationIgnored private var savedBrightness: Double?
    @ObservationIgnored private var appliedBrightness: Double?
    @ObservationIgnored private var savedTheme: ReaderTheme?

    init(brightness: any BrightnessControlling = SystemBrightness()) {
        self.brightness = brightness
    }

    func begin(player: PlaybackController, reader: ReaderController) {
        guard !isActive else { return }
        isActive = true

        let current = brightness.brightness
        let applied = WindDownRules.dimmed(from: current)
        savedBrightness = current
        appliedBrightness = applied
        brightness.brightness = applied

        savedTheme = reader.settings.theme
        reader.settings.theme = .fireside

        player.setSleepTimer(.duration(TimeInterval(WindDownRules.timerMinutes * 60)))
    }

    /// Ends winding down once the timer is no longer running. Called when the
    /// timer stops and again on returning to the app, because a screen that
    /// was locked when the timer ran out could not be touched then.
    func reconcile(timerActive: Bool, reader: ReaderController) {
        guard isActive, !timerActive else { return }
        isActive = false

        if let saved = savedBrightness, let applied = appliedBrightness,
           let restored = WindDownRules.restoredBrightness(
               saved: saved, applied: applied, current: brightness.brightness
           ) {
            brightness.brightness = restored
        }
        // Only if the listener did not pick another theme in the meantime.
        if let saved = savedTheme, reader.settings.theme == .fireside {
            reader.settings.theme = saved
        }
        savedBrightness = nil
        appliedBrightness = nil
        savedTheme = nil
    }
}

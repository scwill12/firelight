import Foundation
import Testing
@testable import ReaderKit

@Suite("Lining the ebook up with the audiobook")
struct AudioTextSyncTests {
    @Test("Without calibration, halfway through the audio is halfway through the text")
    func linear() {
        #expect(AudioTextSync.textProgression(audioProgress: 0.5) == 0.5)
        #expect(AudioTextSync.audioProgress(textProgression: 0.25) == 0.25)
    }

    @Test("A position in seconds maps through the duration, and back")
    func seconds() {
        #expect(AudioTextSync.textProgression(audioPosition: 1800, duration: 3600) == 0.5)
        #expect(AudioTextSync.audioPosition(textProgression: 0.5, duration: 3600) == 1800)
    }

    @Test("The two directions agree with each other")
    func roundTrip() {
        let window: AudioTextSync.Window = (0.04, 0.97)
        for value in stride(from: 0.0, through: 1.0, by: 0.1) {
            let audio = AudioTextSync.audioProgress(textProgression: value, window: window)
            #expect(abs(AudioTextSync.textProgression(audioProgress: audio, window: window) - value) < 1e-9)
        }
    }

    @Test("A foreword is time the text does not move through")
    func foreword() {
        // The audiobook opens with 10% of narration before chapter one.
        let window: AudioTextSync.Window = (0.1, 1.0)
        #expect(AudioTextSync.textProgression(audioProgress: 0.05, window: window) == 0)
        #expect(AudioTextSync.textProgression(audioProgress: 0.1, window: window) == 0)
        #expect(abs(AudioTextSync.textProgression(audioProgress: 0.55, window: window) - 0.5) < 1e-9)
        #expect(AudioTextSync.audioProgress(textProgression: 0, window: window) == 0.1)
    }

    @Test("Credits at the end are time the text has already finished")
    func credits() {
        let window: AudioTextSync.Window = (0, 0.95)
        #expect(AudioTextSync.textProgression(audioProgress: 0.99, window: window) == 1)
    }

    @Test("Results are always within the book")
    func clamps() {
        #expect(AudioTextSync.textProgression(audioProgress: -3) == 0)
        #expect(AudioTextSync.textProgression(audioProgress: 7) == 1)
        #expect(AudioTextSync.audioProgress(textProgression: 2) == 1)
        #expect(AudioTextSync.audioPosition(textProgression: 1, duration: 100) == 100)
    }

    @Test("Nonsense is zero, never a crash or a NaN")
    func nonsense() {
        #expect(AudioTextSync.textProgression(audioProgress: .nan) == 0)
        #expect(AudioTextSync.audioProgress(textProgression: .infinity) == 0)
        #expect(AudioTextSync.textProgression(audioPosition: 10, duration: 0) == 0)
        #expect(AudioTextSync.textProgression(audioPosition: 10, duration: .nan) == 0)
        #expect(AudioTextSync.audioPosition(textProgression: 0.5, duration: -5) == 0)
    }

    @Test("A broken window falls back to the whole audiobook")
    func brokenWindow() {
        #expect(AudioTextSync.textProgression(audioProgress: 0.5, window: (0.6, 0.6)) == 0.5)
        #expect(AudioTextSync.textProgression(audioProgress: 0.5, window: (0.9, 0.1)) == 0.5)
    }

    // MARK: Reading along

    @Test("Close enough, the page stays put")
    func stays() {
        #expect(AudioTextSync.step(target: 0.5003, current: 0.5, lastAutomatic: 0.5) == .stay)
    }

    @Test("Once the audio is a page ahead, the page follows")
    func moves() {
        #expect(AudioTextSync.step(target: 0.51, current: 0.5, lastAutomatic: 0.5) == .move(to: 0.51))
    }

    @Test("A reader who has turned pages themselves is not dragged back")
    func readerMoved() {
        #expect(AudioTextSync.step(target: 0.5, current: 0.6, lastAutomatic: 0.5) == .pausedByReader)
        #expect(AudioTextSync.step(target: 0.5, current: 0.4, lastAutomatic: 0.5) == .pausedByReader)
    }

    @Test("A page that has not arrived is not the reader walking off")
    func pageThatNeverMoves() {
        // Sent to 52%, still showing 0%, and unchanged since the last look:
        // a one-page book, not a reader. Following carries on.
        #expect(AudioTextSync.step(target: 0.55, current: 0, lastAutomatic: 0.52, previous: 0) == .move(to: 0.55))
    }

    @Test("The same page is not requested twice")
    func notRequestedTwice() {
        #expect(AudioTextSync.step(target: 0.5201, current: 0, lastAutomatic: 0.52, previous: 0) == .stay)
    }

    @Test("A reader who moves between two looks has stopped it")
    func movedBetweenLooks() {
        #expect(AudioTextSync.step(target: 0.5, current: 0.7, lastAutomatic: 0.5, previous: 0.5) == .pausedByReader)
    }

    @Test("Before any automatic move there is nothing to have strayed from")
    func firstTick() {
        #expect(AudioTextSync.step(target: 0.5, current: 0.1, lastAutomatic: nil) == .move(to: 0.5))
    }

    @Test("Page-sized drift after a move is not the reader's own, and not worth another request")
    func drift() {
        #expect(AudioTextSync.step(target: 0.52, current: 0.515, lastAutomatic: 0.52) == .stay)
        // But once the audio has moved on by a page, so does the text.
        #expect(AudioTextSync.step(target: 0.53, current: 0.515, lastAutomatic: 0.52) == .move(to: 0.53))
    }
}

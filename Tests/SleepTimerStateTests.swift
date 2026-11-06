import Foundation
import Testing
@testable import PlaybackKit

@Suite("Sleep timer state")
struct SleepTimerStateTests {
    private let t0 = Date(timeIntervalSince1970: 1_000_000)
    private func at(_ seconds: TimeInterval) -> Date { t0.addingTimeInterval(seconds) }

    // MARK: End of chapter

    @Test("The chapter's end is fixed when the timer is set, so crossing it stops the book")
    func chapterTargetDoesNotMove() {
        var state = SleepTimerState()
        state.start(.endOfChapter, now: t0, isPlaying: true, chapterEnd: 600)

        // Playback reaches the boundary. The old code looked the end up again
        // from the new position, found the *next* chapter, and never stopped.
        state.follow(position: 599.8, chapterEnd: 1200)
        #expect(state.hasExpired(now: at(1), position: 599.8, rate: .normal))
        #expect(state.remaining(now: at(1), position: 599.8, rate: .normal)! < 1)
    }

    @Test("It does not stop early")
    func notEarly() {
        var state = SleepTimerState()
        state.start(.endOfChapter, now: t0, isPlaying: true, chapterEnd: 600)
        state.follow(position: 590, chapterEnd: 600)
        #expect(!state.hasExpired(now: at(5), position: 590, rate: .normal))
    }

    @Test("Time left accounts for the speed")
    func rateMatters() {
        var state = SleepTimerState()
        state.start(.endOfChapter, now: t0, isPlaying: true, chapterEnd: 600)
        #expect(state.remaining(now: t0, position: 0, rate: PlaybackRate(2))! == 300)
    }

    @Test("A seek well past the target moves the target instead of firing at once")
    func seekingFollows() {
        var state = SleepTimerState()
        state.start(.endOfChapter, now: t0, isPlaying: true, chapterEnd: 600)
        state.follow(position: 1500, chapterEnd: 1800)
        #expect(!state.hasExpired(now: at(1), position: 1500, rate: .normal))
        #expect(state.remaining(now: at(1), position: 1500, rate: .normal) == 300)
    }

    @Test("A book with no chapters has nothing to wait for, and says so")
    func noChapters() {
        var state = SleepTimerState()
        state.start(.endOfChapter, now: t0, isPlaying: true, chapterEnd: nil)
        #expect(state.remaining(now: t0, position: 5, rate: .normal) == nil)
        #expect(!state.hasExpired(now: t0, position: 5, rate: .normal))
    }

    @Test("Extending an end-of-chapter timer makes it a fixed one")
    func extendChapter() {
        var state = SleepTimerState()
        state.start(.endOfChapter, now: t0, isPlaying: true, chapterEnd: 600)
        state.extend(by: 300, now: at(10), isPlaying: true)
        #expect(state.mode == .duration(300))
        #expect(state.remaining(now: at(10), position: 100, rate: .normal) == 300)
    }

    // MARK: Fixed length

    @Test("A fixed timer counts down while playing")
    func countsDown() {
        var state = SleepTimerState()
        state.start(.duration(900), now: t0, isPlaying: true, chapterEnd: nil)
        #expect(state.remaining(now: at(300), position: 0, rate: .normal) == 600)
        #expect(!state.hasExpired(now: at(899), position: 0, rate: .normal))
        #expect(state.hasExpired(now: at(900), position: 0, rate: .normal))
    }

    @Test("It holds while the book is paused and carries on when it resumes")
    func holdsWhilePaused() {
        var state = SleepTimerState()
        state.start(.duration(900), now: t0, isPlaying: true, chapterEnd: nil)
        state.playbackPaused(now: at(300))

        // Twenty minutes pass. The old code would have expired.
        #expect(state.remaining(now: at(300 + 1200), position: 0, rate: .normal) == 600)
        #expect(!state.hasExpired(now: at(300 + 1200), position: 0, rate: .normal))

        state.playbackResumed(now: at(1500))
        #expect(state.remaining(now: at(1500), position: 0, rate: .normal) == 600)
        #expect(state.remaining(now: at(1560), position: 0, rate: .normal) == 540)
    }

    @Test("Setting one while paused does not start the clock")
    func startedWhilePaused() {
        var state = SleepTimerState()
        state.start(.duration(600), now: t0, isPlaying: false, chapterEnd: nil)
        #expect(state.remaining(now: at(10_000), position: 0, rate: .normal) == 600)
        state.playbackResumed(now: at(10_000))
        #expect(state.remaining(now: at(10_100), position: 0, rate: .normal) == 500)
    }

    @Test("Pausing twice, or resuming twice, changes nothing more")
    func idempotent() {
        var state = SleepTimerState()
        state.start(.duration(600), now: t0, isPlaying: true, chapterEnd: nil)
        state.playbackPaused(now: at(100))
        state.playbackPaused(now: at(500))
        #expect(state.remaining(now: at(900), position: 0, rate: .normal) == 500)
        state.playbackResumed(now: at(1000))
        // A second resume must not re-arm the clock: 100 s have passed since
        // the first, so 400 are left, not 500 again.
        state.playbackResumed(now: at(1100))
        #expect(state.remaining(now: at(1100), position: 0, rate: .normal) == 400)
    }

    @Test("Extending adds time whether it is running or held")
    func extending() {
        var running = SleepTimerState()
        running.start(.duration(600), now: t0, isPlaying: true, chapterEnd: nil)
        running.extend(by: 300, now: at(100), isPlaying: true)
        #expect(running.remaining(now: at(100), position: 0, rate: .normal) == 800)
        #expect(running.mode == .duration(900))

        var held = SleepTimerState()
        held.start(.duration(600), now: t0, isPlaying: true, chapterEnd: nil)
        held.playbackPaused(now: at(100))
        held.extend(by: 300, now: at(200), isPlaying: false)
        #expect(held.remaining(now: at(9999), position: 0, rate: .normal) == 800)
    }

    @Test("Extending an expired timer starts from now, not from the past")
    func extendAfterExpiry() {
        var state = SleepTimerState()
        state.start(.duration(60), now: t0, isPlaying: true, chapterEnd: nil)
        state.extend(by: 300, now: at(500), isPlaying: true)
        #expect(state.remaining(now: at(500), position: 0, rate: .normal) == 300)
    }

    @Test("Off means no timer, and cancelling forgets everything")
    func offAndCancel() {
        var state = SleepTimerState()
        #expect(state.remaining(now: t0, position: 0, rate: .normal) == nil)
        #expect(!state.isActive)
        state.start(.duration(60), now: t0, isPlaying: true, chapterEnd: nil)
        #expect(state.isActive)
        state.cancel()
        #expect(state == SleepTimerState())
        state.extend(by: 300, now: t0, isPlaying: true)
        #expect(!state.isActive)
    }

    @Test("Replacing a timer discards the old one's leftovers")
    func replacing() {
        var state = SleepTimerState()
        state.start(.duration(600), now: t0, isPlaying: false, chapterEnd: nil)
        state.start(.endOfChapter, now: t0, isPlaying: true, chapterEnd: 90)
        #expect(state.remaining(now: at(5), position: 0, rate: .normal) == 90)
    }
}

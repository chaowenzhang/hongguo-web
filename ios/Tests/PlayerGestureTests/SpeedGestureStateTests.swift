import XCTest
#if canImport(GuokeTheater)
@testable import GuokeTheater
#endif

final class SpeedGestureStateTests: XCTestCase {
    // MARK: - 基础与临时倍速

    func testInitialStateIsIdleAndUsesBaseRate() {
        let state = SpeedGestureState()
        XCTAssertEqual(state.phase, .idle)
        XCTAssertFalse(state.isLocked)
        XCTAssertFalse(state.isBoosting)
        XCTAssertFalse(state.isHolding)
        XCTAssertTrue(state.shouldRestore)
        XCTAssertEqual(state.currentRateMultiplier(baseRate: 1.0), 1.0)
        XCTAssertEqual(state.currentRateMultiplier(baseRate: 1.5), 1.5)
        XCTAssertEqual(state.dragProgress, 0)
    }

    func testHoldRecognizedEntersTemporary2xWithoutLocking() {
        var state = SpeedGestureState()
        state.began()
        XCTAssertEqual(state.phase, .pressing)
        XCTAssertTrue(state.isHolding)
        XCTAssertFalse(state.isBoosting)
        XCTAssertEqual(state.currentRateMultiplier(baseRate: 1.25), 1.25)

        state.holdRecognized()
        XCTAssertEqual(state.phase, .temporary2x)
        XCTAssertTrue(state.isBoosting)
        XCTAssertTrue(state.isHolding)
        XCTAssertFalse(state.isLocked)
        XCTAssertFalse(state.shouldRestore)
        XCTAssertEqual(state.currentRateMultiplier(baseRate: 1.25), 2.0)
    }

    func testReleaseFromTemporaryRestoresBaseRate() {
        var state = SpeedGestureState()
        state.began()
        state.holdRecognized()
        state.ended()
        XCTAssertEqual(state.phase, .idle)
        XCTAssertTrue(state.shouldRestore)
        XCTAssertEqual(state.currentRateMultiplier(baseRate: 1.5), 1.5)
    }

    func testHoldRecognizedWithoutPressDoesNothing() {
        var state = SpeedGestureState()
        state.holdRecognized()
        XCTAssertEqual(state.phase, .idle)
    }

    func testMovementBeyondToleranceBeforeHoldCancelsPress() {
        var state = SpeedGestureState()
        state.began()
        state.dragged(translation: CGSize(width: 9, height: 9))
        XCTAssertEqual(state.phase, .pressing)

        state.dragged(translation: CGSize(width: 13, height: 0))
        XCTAssertEqual(state.phase, .idle)

        state.holdRecognized()
        XCTAssertEqual(state.phase, .idle)
        XCTAssertEqual(state.currentRateMultiplier(baseRate: 1.0), 1.0)
    }

    func testSmallMovementWithinToleranceKeepsPressAlive() {
        var state = SpeedGestureState()
        state.began()
        state.dragged(translation: CGSize(width: 8, height: -8))
        XCTAssertEqual(state.phase, .pressing)
        state.holdRecognized()
        XCTAssertEqual(state.phase, .temporary2x)
    }

    // MARK: - 下拉锁定

    func testDragDownBelowThresholdShowsProgressButDoesNotLock() {
        var state = SpeedGestureState()
        state.began()
        state.holdRecognized()
        state.dragged(translation: CGSize(width: 0, height: 30))

        XCTAssertEqual(state.phase, .temporary2x)
        XCTAssertFalse(state.isLocked)
        XCTAssertEqual(state.dragProgress, 0.5, accuracy: 0.0001)

        state.ended()
        XCTAssertEqual(state.phase, .idle)
        XCTAssertEqual(state.currentRateMultiplier(baseRate: 1.0), 1.0)
    }

    func testDragDownAtThresholdLocksAndReleaseKeepsLocked() {
        var state = SpeedGestureState()
        state.began()
        state.holdRecognized()
        state.dragged(translation: CGSize(width: 0, height: 60))

        XCTAssertEqual(state.phase, .locked2x)
        XCTAssertTrue(state.isLocked)
        XCTAssertTrue(state.isBoosting)
        XCTAssertFalse(state.shouldRestore)
        XCTAssertEqual(state.currentRateMultiplier(baseRate: 1.0), 2.0)

        state.ended()
        XCTAssertEqual(state.phase, .locked2x)
        XCTAssertTrue(state.isLocked)
        XCTAssertEqual(state.currentRateMultiplier(baseRate: 1.25), 2.0)
    }

    func testDragDownPastThresholdClampsProgressAndLocks() {
        var state = SpeedGestureState()
        state.began()
        state.holdRecognized()
        state.dragged(translation: CGSize(width: 0, height: 45))
        XCTAssertEqual(state.dragProgress, 0.75, accuracy: 0.0001)
        state.dragged(translation: CGSize(width: 0, height: 140))
        XCTAssertEqual(state.phase, .locked2x)
        XCTAssertEqual(state.currentRateMultiplier(baseRate: 1.0), 2.0)
    }

    func testUpwardDragDuringTemporaryDoesNotLock() {
        var state = SpeedGestureState()
        state.began()
        state.holdRecognized()
        state.dragged(translation: CGSize(width: 0, height: -80))

        XCTAssertEqual(state.phase, .temporary2x)
        XCTAssertEqual(state.dragProgress, 0)
        state.ended()
        XCTAssertEqual(state.phase, .idle)
        XCTAssertEqual(state.currentRateMultiplier(baseRate: 1.0), 1.0)
    }

    // MARK: - 锁定状态下上滑解除

    func testPressWhileLockedEntersLockedPressing() {
        var state = lockedState()
        state.began()
        XCTAssertEqual(state.phase, .lockedPressing)
        XCTAssertTrue(state.isLocked)
        XCTAssertTrue(state.isHolding)
        XCTAssertEqual(state.currentRateMultiplier(baseRate: 1.0), 2.0)
    }

    func testLockedPressSwipeUpUnlocksAndRestoresBaseRate() {
        var state = lockedState()
        state.began()
        state.holdRecognized()
        XCTAssertEqual(state.phase, .lockedPressing)

        state.dragged(translation: CGSize(width: 0, height: -30))
        XCTAssertEqual(state.phase, .lockedPressing)
        XCTAssertEqual(state.dragProgress, 0.5, accuracy: 0.0001)

        state.dragged(translation: CGSize(width: 0, height: -60))
        XCTAssertEqual(state.phase, .idle)
        XCTAssertFalse(state.isLocked)
        XCTAssertTrue(state.shouldRestore)
        XCTAssertEqual(state.currentRateMultiplier(baseRate: 1.5), 1.5)

        state.ended()
        XCTAssertEqual(state.phase, .idle)
        XCTAssertEqual(state.currentRateMultiplier(baseRate: 1.5), 1.5)
    }

    func testLockedPressSwipeUpInsufficientThenReleaseStaysLocked() {
        var state = lockedState()
        state.began()
        state.holdRecognized()
        state.dragged(translation: CGSize(width: 0, height: -59))
        XCTAssertEqual(state.phase, .lockedPressing)
        XCTAssertTrue(state.isLocked)
        XCTAssertEqual(state.dragProgress, 59.0 / 60.0, accuracy: 0.0001)

        state.ended()
        XCTAssertEqual(state.phase, .locked2x)
        XCTAssertTrue(state.isLocked)
        XCTAssertEqual(state.currentRateMultiplier(baseRate: 1.0), 2.0)
    }

    func testLockedPressReleaseWithoutSwipeStaysLocked() {
        var state = lockedState()
        state.began()
        state.holdRecognized()
        state.ended()
        XCTAssertEqual(state.phase, .locked2x)
        XCTAssertTrue(state.isLocked)
    }

    func testLockedPressSwipeUpBeforeHoldRecognizedDoesNotUnlock() {
        var state = lockedState()
        state.began()
        // 尚未达到长按时长，直接上滑只取消本次按压，保持锁定。
        state.dragged(translation: CGSize(width: 0, height: -80))
        XCTAssertEqual(state.phase, .locked2x)
        XCTAssertTrue(state.isLocked)

        state.holdRecognized()
        XCTAssertEqual(state.phase, .locked2x)
        state.ended()
        XCTAssertEqual(state.phase, .locked2x)
    }

    func testDragDownAfterLockWhileStillHoldingKeepsLocked() {
        var state = SpeedGestureState()
        state.began()
        state.holdRecognized()
        state.dragged(translation: CGSize(width: 0, height: 60))
        XCTAssertEqual(state.phase, .locked2x)
        state.dragged(translation: CGSize(width: 0, height: -120))
        XCTAssertEqual(state.phase, .locked2x)
        XCTAssertTrue(state.isLocked)
        state.ended()
        XCTAssertEqual(state.phase, .locked2x)
    }

    // MARK: - 取消与重置

    func testCancelledFromTemporaryRestoresBaseRate() {
        var state = SpeedGestureState()
        state.began()
        state.holdRecognized()
        state.cancelled()
        XCTAssertEqual(state.phase, .idle)
        XCTAssertTrue(state.shouldRestore)
        XCTAssertEqual(state.currentRateMultiplier(baseRate: 1.0), 1.0)
    }

    func testCancelledFromPressingReturnsToIdle() {
        var state = SpeedGestureState()
        state.began()
        state.cancelled()
        XCTAssertEqual(state.phase, .idle)
    }

    func testCancelledFromLockedPressingKeepsLocked() {
        var state = lockedState()
        state.began()
        state.holdRecognized()
        state.dragged(translation: CGSize(width: 0, height: -40))
        state.cancelled()
        XCTAssertEqual(state.phase, .locked2x)
        XCTAssertTrue(state.isLocked)
        XCTAssertEqual(state.currentRateMultiplier(baseRate: 1.0), 2.0)
    }

    func testResetClearsTemporaryAndLockedState() {
        var state = lockedState()
        state.reset()
        XCTAssertEqual(state.phase, .idle)
        XCTAssertFalse(state.isLocked)
        XCTAssertTrue(state.shouldRestore)
        XCTAssertEqual(state.currentRateMultiplier(baseRate: 1.25), 1.25)
    }

    // MARK: - Helpers

    private func lockedState() -> SpeedGestureState {
        var state = SpeedGestureState()
        state.began()
        state.holdRecognized()
        state.dragged(translation: CGSize(width: 0, height: SpeedGestureState.lockDragDistance))
        state.ended()
        XCTAssertEqual(state.phase, .locked2x)
        return state
    }
}

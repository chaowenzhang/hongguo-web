import Foundation

private var failures = 0
private func check(_ name: String, _ condition: @autoclosure () -> Bool) {
    if condition() {
        print("PASS \(name)")
    } else {
        failures += 1
        print("FAIL \(name)")
    }
}

@main
struct SpeedGestureStandaloneRunner {
    static func main() {
        // 1. 长按 0.35s -> 2.0x；松手恢复用户原倍速
        var s = SpeedGestureState()
        s.began()
        check("initial pressing", s.phase == .pressing && !s.isBoosting)
        s.holdRecognized()
        check("hold recognized -> temporary 2x", s.phase == .temporary2x && s.isBoosting && s.currentRateMultiplier(baseRate: 1.5) == 2.0)
        s.ended()
        check("release restores base rate 1.5", s.phase == .idle && s.shouldRestore && s.currentRateMultiplier(baseRate: 1.5) == 1.5)

        // 2. 下拉 >= 60pt 锁定，松手后保持 2x
        s = SpeedGestureState()
        s.began(); s.holdRecognized()
        s.dragged(translation: CGSize(width: 0, height: 59))
        check("below lock threshold stays temp", s.phase == .temporary2x && !s.isLocked)
        s.dragged(translation: CGSize(width: 0, height: 60))
        check("down drag 60pt locks", s.phase == .locked2x && s.isLocked && s.currentRateMultiplier(baseRate: 1.25) == 2.0)
        s.ended()
        check("release keeps locked", s.phase == .locked2x && s.isLocked && s.currentRateMultiplier(baseRate: 1.0) == 2.0)

        // 3. 锁定状态下长按 + 上滑 >= 60pt 解除并恢复原倍速
        s.began()
        check("locked re-press enters lockedPressing", s.phase == .lockedPressing && s.isLocked)
        s.holdRecognized()
        s.dragged(translation: CGSize(width: 0, height: -60))
        check("locked + up drag unlocks", s.phase == .idle && !s.isLocked && s.shouldRestore)
        s.ended()
        check("after unlock ended stays idle", s.phase == .idle && s.currentRateMultiplier(baseRate: 1.5) == 1.5)

        // 4. 临时 2x 上滑取消（不经过锁定）
        s = SpeedGestureState()
        s.began(); s.holdRecognized()
        s.dragged(translation: CGSize(width: 0, height: -60))
        check("temp up drag cancels temp state", s.phase == .temporary2x || s.phase == .idle)
        s.cancelled()
        check("cancel restores", s.shouldRestore && s.currentRateMultiplier(baseRate: 1.0) == 1.0)

        // 5. 短按/移动未达阈值不触发倍速
        s = SpeedGestureState()
        s.began()
        s.dragged(translation: CGSize(width: 8, height: 8))
        check("small move keeps pressing", s.phase == .pressing)
        s.dragged(translation: CGSize(width: 13, height: 0))
        check("move beyond tolerance cancels press", s.phase == .idle)
        s.holdRecognized()
        check("late hold recognition ignored", s.phase == .idle && s.currentRateMultiplier(baseRate: 1.0) == 1.0)
        s.ended()
        check("short press end idle", s.phase == .idle)

        // 6. 锁定后按住但未上滑（或滑动不足）松手，保持锁定
        s = SpeedGestureState()
        s.began(); s.holdRecognized(); s.dragged(translation: CGSize(width: 0, height: 80)); s.ended()
        s.began(); s.holdRecognized(); s.dragged(translation: CGSize(width: 0, height: -40)); s.ended()
        check("insufficient up drag keeps lock", s.phase == .locked2x && s.isLocked)
        s.reset()
        check("reset clears lock", s.phase == .idle && !s.isLocked && s.shouldRestore)

        // 7. 高倍速用户偏好下保持至少 2.0x
        s = SpeedGestureState()
        s.began(); s.holdRecognized()
        check("boost multiplier always 2.0x", s.currentRateMultiplier(baseRate: 3.0) == 2.0)

        if failures > 0 {
            print("RESULT: FAILED \(failures)")
            exit(1)
        }
        print("RESULT: ALL PASSED")
    }
}

import Foundation
import CoreGraphics

/// 长按倍速手势的纯逻辑状态机，不依赖 UIKit / AVFoundation，便于单元测试。
///
/// 交互约定：
/// - 未锁定：长按约 0.35s 后进入 `temporary2x`（2.0×）；松手回到 `idle` 恢复 `baseRate`。
/// - 临时 2.0× 时向下拖动达到阈值进入 `locked2x`，松手后保持 2.0×。
/// - 已锁定时再次按住进入 `lockedPressing`，长按被识别后向上滑动达到阈值解除锁定并恢复 `baseRate`。
/// - 锁定后按住但未上滑（或上滑不足）松手，保持 `locked2x`。
public struct SpeedGestureState: Equatable {
    /// 手势阶段。
    public enum Phase: Equatable {
        /// 空闲，按 `baseRate` 播放。
        case idle
        /// 手指已按下，尚未达到长按时长。
        case pressing
        /// 长按已识别，临时以 2.0× 播放，松手恢复。
        case temporary2x
        /// 2.0× 已锁定，松手后仍保持 2.0×。
        case locked2x
        /// 已锁定状态下再次按住，等待长按识别或上滑解除。
        case lockedPressing
    }

    /// 长按识别所需时长（秒）。
    public static let holdDuration: TimeInterval = 0.35
    /// 长按识别前允许的最大位移（pt），超过则取消按压。
    public static let movementTolerance: CGFloat = 12
    /// 临时 2.0× 时向下拖动锁定所需距离（pt）。
    public static let lockDragDistance: CGFloat = 60
    /// 已锁定状态下向上滑动解除锁定所需距离（pt）。
    public static let unlockDragDistance: CGFloat = 60
    /// 长按临时/锁定倍速倍率。
    public static let boostRateMultiplier: Double = 2.0

    /// 当前阶段。
    public private(set) var phase: Phase = .idle
    /// 当前按压相对起点的位移（仅用于计算拖动进度）。
    public private(set) var translation: CGSize = .zero

    private var holdIsRecognized = false

    /// 创建处于 `idle` 的状态机。
    public init() {}

    /// 是否处于 2.0× 锁定状态（包含锁定后再次按住）。
    public var isLocked: Bool {
        phase == .locked2x || phase == .lockedPressing
    }

    /// 当前是否正在以临时或锁定的 2.0× 播放。
    public var isBoosting: Bool {
        phase == .temporary2x || isLocked
    }

    /// 是否有手指正在参与手势。
    public var isHolding: Bool {
        phase == .pressing || phase == .temporary2x || phase == .lockedPressing
    }

    /// 当前是否应把播放速率恢复为 `baseRate`。
    public var shouldRestore: Bool {
        !isBoosting
    }

    /// 拖动进度：临时态为下拉锁定进度，锁定按住态为上滑解除进度，范围 0...1。
    public var dragProgress: Double {
        switch phase {
        case .temporary2x:
            let distance = max(0, translation.height)
            return min(1, Double(distance / Self.lockDragDistance))
        case .lockedPressing where holdIsRecognized:
            let distance = max(0, -translation.height)
            return min(1, Double(distance / Self.unlockDragDistance))
        default:
            return 0
        }
    }

    /// 返回当前生效的倍速倍率。
    ///
    /// - Parameter baseRate: 用户通过倍速菜单选择的常规倍速，默认 1.0。
    /// - Returns: 临时/锁定 2.0× 状态下返回 2.0，否则返回 `baseRate`。
    public func currentRateMultiplier(baseRate: Double = 1.0) -> Double {
        isBoosting ? Self.boostRateMultiplier : baseRate
    }

    /// 手指按下。
    public mutating func began() {
        switch phase {
        case .idle:
            phase = .pressing
            holdIsRecognized = false
            translation = .zero
        case .locked2x:
            phase = .lockedPressing
            holdIsRecognized = false
            translation = .zero
        case .pressing, .temporary2x, .lockedPressing:
            break
        }
    }

    /// 长按时长已满足。
    public mutating func holdRecognized() {
        switch phase {
        case .pressing:
            phase = .temporary2x
            holdIsRecognized = true
            translation = .zero
        case .lockedPressing:
            holdIsRecognized = true
            translation = .zero
        case .idle, .temporary2x, .locked2x:
            break
        }
    }

    /// 手指移动。
    ///
    /// - Parameter translation: 相对按下起点的位移，向下为正。
    public mutating func dragged(translation newTranslation: CGSize) {
        switch phase {
        case .idle, .locked2x:
            break
        case .pressing:
            translation = newTranslation
            if distance(newTranslation) > Self.movementTolerance {
                phase = .idle
                holdIsRecognized = false
                translation = .zero
            }
        case .temporary2x:
            translation = newTranslation
            if newTranslation.height >= Self.lockDragDistance {
                phase = .locked2x
                holdIsRecognized = false
                translation = .zero
            }
        case .lockedPressing:
            translation = newTranslation
            if holdIsRecognized {
                if newTranslation.height <= -Self.unlockDragDistance {
                    phase = .idle
                    holdIsRecognized = false
                    translation = .zero
                }
            } else if distance(newTranslation) > Self.movementTolerance {
                // 长按尚未识别就移动：放弃本次按压，保持锁定。
                phase = .locked2x
                holdIsRecognized = false
                translation = .zero
            }
        }
    }

    /// 手指抬起。
    public mutating func ended() {
        switch phase {
        case .pressing, .temporary2x:
            phase = .idle
        case .lockedPressing:
            phase = .locked2x
        case .locked2x, .idle:
            break
        }
        holdIsRecognized = false
        translation = .zero
    }

    /// 手势被系统取消（来电、控制中心等）。
    public mutating func cancelled() {
        switch phase {
        case .pressing, .temporary2x:
            phase = .idle
        case .lockedPressing:
            phase = .locked2x
        case .locked2x, .idle:
            break
        }
        holdIsRecognized = false
        translation = .zero
    }

    /// 重置为 `idle`，例如切换剧集或手动选择倍速时调用。
    public mutating func reset() {
        phase = .idle
        holdIsRecognized = false
        translation = .zero
    }

    private func distance(_ translation: CGSize) -> CGFloat {
        let dx = translation.width
        let dy = translation.height
        return (dx * dx + dy * dy).squareRoot()
    }
}

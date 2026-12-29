import AVFoundation
import Foundation
import SwiftUI
import UIKit

/// 自定义视频画面视图：`layerClass` 为 `AVPlayerLayer`，直接处理触摸手势，
/// 不使用系统 `VideoPlayer` 控件，因此不会出现系统长按菜单。
final class PlayerSurfaceView: UIView {
    override class var layerClass: AnyClass {
        AVPlayerLayer.self
    }

    var playerLayer: AVPlayerLayer {
        layer as! AVPlayerLayer
    }

    var player: AVPlayer? {
        get { playerLayer.player }
        set { playerLayer.player = newValue }
    }

    var onTouchBegan: (() -> Void)?
    var onHoldRecognized: (() -> Void)?
    var onTouchDragged: ((CGSize) -> Void)?
    var onTouchEnded: (() -> Void)?
    var onTouchCancelled: (() -> Void)?
    var onSingleTap: (() -> Void)?
    var onDoubleTap: (() -> Void)?

    private var activeTouch: UITouch?
    private var startLocation: CGPoint = .zero
    private var isHolding = false
    private var didCancelPress = false
    private var holdTimer: Timer?
    private var singleTapTimer: Timer?

    private let singleTapDelay: TimeInterval = 0.28

    override init(frame: CGRect) {
        super.init(frame: frame)
        configure()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configure()
    }

    private func configure() {
        backgroundColor = .black
        isOpaque = true
        isMultipleTouchEnabled = false
        isUserInteractionEnabled = true
        playerLayer.videoGravity = .resizeAspect
        playerLayer.backgroundColor = UIColor.black.cgColor
        accessibilityLabel = "播放画面"
    }

    /// 释放定时器与回调，`dismantleUIView` 时调用。
    func cleanup() {
        holdTimer?.invalidate()
        holdTimer = nil
        singleTapTimer?.invalidate()
        singleTapTimer = nil
        activeTouch = nil
        isHolding = false
        didCancelPress = false
        playerLayer.player = nil
        onTouchBegan = nil
        onHoldRecognized = nil
        onTouchDragged = nil
        onTouchEnded = nil
        onTouchCancelled = nil
        onSingleTap = nil
        onDoubleTap = nil
    }

    // MARK: - Touch handling

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard activeTouch == nil, let touch = touches.first else { return }
        activeTouch = touch
        startLocation = touch.location(in: self)
        isHolding = false
        didCancelPress = false
        holdTimer?.invalidate()
        holdTimer = nil

        onTouchBegan?()

        let timer = Timer(timeInterval: SpeedGestureState.holdDuration, repeats: false) { [weak self] _ in
            self?.holdTimerFired()
        }
        holdTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let active = activeTouch, touches.contains(active) else { return }
        let location = active.location(in: self)
        let translation = CGSize(
            width: location.x - startLocation.x,
            height: location.y - startLocation.y
        )

        if isHolding {
            onTouchDragged?(translation)
        } else if !didCancelPress {
            let tolerance = SpeedGestureState.movementTolerance
            let distanceSquared = translation.width * translation.width + translation.height * translation.height
            if distanceSquared > tolerance * tolerance {
                didCancelPress = true
                holdTimer?.invalidate()
                holdTimer = nil
                onTouchCancelled?()
            }
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let active = activeTouch, touches.contains(active) else { return }
        let wasHolding = isHolding
        let wasCancelled = didCancelPress

        holdTimer?.invalidate()
        holdTimer = nil
        activeTouch = nil
        isHolding = false
        didCancelPress = false

        if wasCancelled {
            return
        }

        onTouchEnded?()
        if wasHolding {
            return
        }
        registerTap()
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let active = activeTouch, touches.contains(active) else { return }
        holdTimer?.invalidate()
        holdTimer = nil
        activeTouch = nil
        isHolding = false
        didCancelPress = false
        onTouchCancelled?()
    }

    private func holdTimerFired() {
        guard activeTouch != nil else { return }
        holdTimer = nil
        singleTapTimer?.invalidate()
        singleTapTimer = nil
        isHolding = true
        onHoldRecognized?()
    }

    private func registerTap() {
        if let pending = singleTapTimer {
            pending.invalidate()
            singleTapTimer = nil
            onDoubleTap?()
            return
        }
        let timer = Timer(timeInterval: singleTapDelay, repeats: false) { [weak self] _ in
            self?.singleTapTimer = nil
            self?.onSingleTap?()
        }
        singleTapTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }
}

/// SwiftUI 包装的视频画面视图，触摸事件回调给 `PlayerScreen` / `PlayerViewModel`。
struct PlayerLayerView: UIViewRepresentable {
    let player: AVPlayer
    let onTouchBegan: () -> Void
    let onHoldRecognized: () -> Void
    let onTouchDragged: (CGSize) -> Void
    let onTouchEnded: () -> Void
    let onTouchCancelled: () -> Void
    let onSingleTap: () -> Void
    let onDoubleTap: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> PlayerSurfaceView {
        let view = PlayerSurfaceView()
        view.player = player
        applyCallbacks(to: view)
        return view
    }

    func updateUIView(_ uiView: PlayerSurfaceView, context: Context) {
        if uiView.player !== player {
            uiView.player = player
        }
        applyCallbacks(to: uiView)
    }

    static func dismantleUIView(_ uiView: PlayerSurfaceView, coordinator: Coordinator) {
        uiView.cleanup()
    }

    private func applyCallbacks(to view: PlayerSurfaceView) {
        view.onTouchBegan = onTouchBegan
        view.onHoldRecognized = onHoldRecognized
        view.onTouchDragged = onTouchDragged
        view.onTouchEnded = onTouchEnded
        view.onTouchCancelled = onTouchCancelled
        view.onSingleTap = onSingleTap
        view.onDoubleTap = onDoubleTap
    }

    final class Coordinator {}
}

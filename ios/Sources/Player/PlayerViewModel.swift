import AVFoundation
import Foundation
import Observation
import UIKit

/// 播放器 HUD 展示内容。
struct PlayerHUDContent: Equatable {
    enum Kind: Equatable {
        case boosting
        case locking
        case locked
        case unlocking
        case restored
    }

    let kind: Kind
    let rate: Double
    let progress: Double
    let title: String
    let hint: String
    let icon: String

    var showsProgress: Bool {
        kind == .locking || kind == .unlocking
    }
}

/// 原生播放器视图模型：管理 AVPlayer、倍速手势、HUD、选集与自动连播。
@MainActor
@Observable
final class PlayerViewModel {
    // MARK: - 播放数据

    let items: [PlaybackItem]
    let player: AVPlayer

    private(set) var currentIndex: Int
    private(set) var currentTime: Double = 0
    private(set) var durationSeconds: Double = 0
    private(set) var bufferedProgress: Double = 0
    private(set) var isBuffering: Bool = false
    private(set) var isLikelyToKeepUp: Bool = false
    private(set) var isPlaying: Bool = false
    private(set) var errorMessage: String?
    private(set) var baseRate: Double = 1.0
    private(set) var hud: PlayerHUDContent?
    private(set) var gestureState = SpeedGestureState()
    var autoNextEnabled: Bool = true

    @ObservationIgnored var onEpisodeChange: ((Int) -> Void)?

    // MARK: - 内部状态

    @ObservationIgnored private var playbackIntent = false
    @ObservationIgnored private var hasEnded = false
    @ObservationIgnored private var hasStarted = false
    @ObservationIgnored private var pendingResumeTime: Double?
    @ObservationIgnored private var savedPositions: [Int: Double] = [:]
    @ObservationIgnored private var itemGeneration = 0
    @ObservationIgnored private var wasPlayingBeforeInterruption = false

    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var playerObservation: NSKeyValueObservation?
    @ObservationIgnored private var itemObservations: [NSKeyValueObservation] = []
    @ObservationIgnored private var endObserver: NSObjectProtocol?
    @ObservationIgnored private var sessionObservers: [NSObjectProtocol] = []
    @ObservationIgnored private var hudHideTask: Task<Void, Never>?

    private let hudAutoHideDelay: Double = 1.25

    // MARK: - 初始化

    /// 创建播放器视图模型。
    ///
    /// - Parameters:
    ///   - items: 剧集列表，不能为空时才会加载播放。
    ///   - startIndex: 起始集索引，会自动夹取到合法范围。
    ///   - player: 可注入的 `AVPlayer`，默认新建实例，便于测试替换。
    init(items: [PlaybackItem], startIndex: Int = 0, player: AVPlayer = AVPlayer()) {
        self.items = items
        self.player = player
        if items.isEmpty {
            self.currentIndex = 0
        } else {
            self.currentIndex = min(max(startIndex, 0), items.count - 1)
        }
        self.player.automaticallyWaitsToMinimizeStalling = true
        self.player.defaultRate = 1.0
        observePlayerIfNeeded()
        observeAudioSessionIfNeeded()
    }

    // MARK: - 派生属性

    /// 当前播放条目。
    var currentItem: PlaybackItem? {
        items.indices.contains(currentIndex) ? items[currentIndex] : nil
    }

    /// 当前进度，范围 0...1。
    var progress: Double {
        guard durationSeconds > 0 else { return 0 }
        return min(max(currentTime / durationSeconds, 0), 1)
    }

    /// 当前生效倍率（含长按临时/锁定倍速）。
    var effectiveRate: Double {
        gestureState.currentRateMultiplier(baseRate: baseRate)
    }

    /// 当前是否处于 2.0× 锁定状态。
    var isLocked: Bool {
        gestureState.isLocked
    }

    /// 是否存在下一集。
    var hasNextEpisode: Bool {
        currentIndex + 1 < items.count
    }

    /// 将倍率格式化为 “1.0× / 1.25× / 1.5× / 2.0×”。
    static func formatRate(_ rate: Double) -> String {
        let rounded = (rate * 100).rounded() / 100
        if rounded == rounded.rounded() {
            return String(format: "%.1f×", rounded)
        }
        return String(format: "%g×", rounded)
    }

    // MARK: - 生命周期

    /// 开始加载起始集并自动播放，可重复调用。
    func start() {
        guard !hasStarted else { return }
        hasStarted = true
        observePlayerIfNeeded()
        observeAudioSessionIfNeeded()
        guard !items.isEmpty else { return }
        loadItem(at: currentIndex, resumeTime: savedPositions[currentIndex], autoPlay: true)
    }

    /// 停止播放并清理观察者、音频会话与 HUD，页面消失时调用。
    func teardown() {
        hudHideTask?.cancel()
        hudHideTask = nil
        hud = nil
        gestureState.reset()
        player.pause()
        playbackIntent = false
        isPlaying = false
        isBuffering = false
        invalidateItemObservers()
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
        if let timeObserver {
            player.removeTimeObserver(timeObserver)
            self.timeObserver = nil
        }
        playerObservation?.invalidate()
        playerObservation = nil
        sessionObservers.forEach { NotificationCenter.default.removeObserver($0) }
        sessionObservers.removeAll()
        player.replaceCurrentItem(with: nil)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        hasStarted = false
    }

    // MARK: - 播放控制

    /// 播放/暂停切换。
    func togglePlayPause() {
        if isPlaying {
            pause()
        } else {
            play()
        }
    }

    /// 开始或继续播放；已播完时会从头开始。
    func play() {
        guard !items.isEmpty else { return }
        if hasEnded || (durationSeconds > 0 && currentTime >= durationSeconds - 0.25) {
            hasEnded = false
            seek(to: 0)
        }
        activateAudioSession()
        playbackIntent = true
        isPlaying = true
        let rate = Float(effectiveRate)
        player.defaultRate = rate
        if player.rate == 0 {
            player.play()
        } else if abs(player.rate - rate) > 0.001 {
            player.rate = rate
        }
        refreshBuffering()
    }

    /// 暂停播放。
    func pause() {
        playbackIntent = false
        isPlaying = false
        isBuffering = false
        player.pause()
    }

    /// 跳转到指定秒数。
    ///
    /// - Parameter seconds: 目标时间（秒），会自动夹取到 0...duration。
    func seek(to seconds: Double) {
        guard !items.isEmpty else { return }
        let upperBound = durationSeconds > 0 ? durationSeconds : max(seconds, 0)
        let clamped = min(max(seconds, 0), upperBound)
        let time = CMTime(seconds: clamped, preferredTimescale: 600)
        currentTime = clamped
        hasEnded = false
        player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] finished in
            guard finished else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.currentTime = clamped
                if self.playbackIntent,
                   !self.hasEnded,
                   self.player.rate == 0,
                   self.player.timeControlStatus != .waitingToPlayAtSpecifiedRate {
                    self.player.defaultRate = Float(self.effectiveRate)
                    self.player.play()
                }
            }
        }
    }

    /// 按进度跳转。
    ///
    /// - Parameter progress: 目标进度，范围 0...1。
    func seek(toProgress progress: Double) {
        guard durationSeconds > 0 else { return }
        seek(to: min(max(progress, 0), 1) * durationSeconds)
    }

    /// 重新加载当前集并尽量保留当前进度。
    func retry() {
        guard !items.isEmpty else { return }
        let resume = currentTime > 1 ? currentTime : nil
        loadItem(at: currentIndex, resumeTime: resume, autoPlay: true)
    }

    // MARK: - 选集与倍速

    /// 切换到指定集。
    ///
    /// - Parameter index: 目标集索引。
    func selectEpisode(at index: Int) {
        guard items.indices.contains(index), index != currentIndex else { return }
        switchToEpisode(at: index)
    }

    /// 播放下一集（若存在）。
    func playNext() {
        let next = currentIndex + 1
        guard items.indices.contains(next) else { return }
        switchToEpisode(at: next)
    }

    /// 设置常规倍速（倍速菜单选择的值），同时解除长按锁定。
    ///
    /// - Parameter rate: 目标常规倍速，如 1.0 / 1.25 / 1.5 / 2.0。
    func setBaseRate(_ rate: Double) {
        guard rate.isFinite, rate > 0 else { return }
        baseRate = (rate * 100).rounded() / 100
        if gestureState.isBoosting || gestureState.isHolding {
            gestureState.reset()
            hideHUD()
        }
        applyEffectiveRate()
    }

    // MARK: - 手势事件

    /// 手指按下。
    func gestureBegan() {
        gestureState.began()
    }

    /// 长按时长已满足。
    func gestureHoldRecognized() {
        let previous = gestureState.phase
        gestureState.holdRecognized()
        let current = gestureState.phase

        if previous == .pressing, current == .temporary2x {
            applyEffectiveRate()
            showHUD(makeBoostingHUD(progress: 0))
            triggerHaptic(.medium)
        } else if current == .lockedPressing {
            showHUD(makeUnlockingHUD(progress: gestureState.dragProgress))
            triggerHaptic(.medium)
        }
    }

    /// 长按激活后的拖动。
    ///
    /// - Parameter translation: 相对按下起点的位移，向下为正。
    func gestureDragged(translation: CGSize) {
        let previous = gestureState.phase
        gestureState.dragged(translation: translation)
        let current = gestureState.phase

        switch (previous, current) {
        case (.temporary2x, .temporary2x):
            showHUD(makeBoostingHUD(progress: gestureState.dragProgress))
        case (.temporary2x, .locked2x):
            applyEffectiveRate()
            showHUD(makeLockedHUD(), autoHideAfter: hudAutoHideDelay)
            triggerHaptic(.medium)
        case (.lockedPressing, .lockedPressing):
            showHUD(makeUnlockingHUD(progress: gestureState.dragProgress))
        case (.lockedPressing, .idle):
            applyEffectiveRate()
            showHUD(makeRestoredHUD(icon: "lock.open.fill", hint: "已解除 2.0× 锁定"), autoHideAfter: hudAutoHideDelay)
            triggerHaptic(.light)
        default:
            break
        }
    }

    /// 手指抬起。
    func gestureEnded() {
        let previous = gestureState.phase
        gestureState.ended()

        switch previous {
        case .temporary2x:
            applyEffectiveRate()
            showHUD(makeRestoredHUD(icon: "speedometer", hint: "当前 \(Self.formatRate(baseRate))"), autoHideAfter: hudAutoHideDelay)
            triggerHaptic(.light)
        case .lockedPressing:
            hideHUD()
        case .locked2x:
            if hud != nil {
                scheduleHUDHide(after: hudAutoHideDelay)
            }
        case .pressing, .idle:
            break
        }
    }

    /// 手势被系统取消。
    func gestureCancelled() {
        let previous = gestureState.phase
        gestureState.cancelled()

        switch previous {
        case .temporary2x:
            applyEffectiveRate()
            hideHUD()
        case .pressing, .lockedPressing:
            hideHUD()
        case .locked2x, .idle:
            break
        }
    }

    /// 重置手势与倍速锁定（切集或外部主动重置时调用）。
    func resetGesture() {
        gestureState.reset()
        hideHUD()
        applyEffectiveRate()
    }

    // MARK: - 选集实现

    private func switchToEpisode(at index: Int) {
        saveCurrentProgress()
        prepareForEpisodeSwitch()
        let resume = savedPositions[index]
        loadItem(at: index, resumeTime: resume, autoPlay: true)
        onEpisodeChange?(index)
    }

    private func prepareForEpisodeSwitch() {
        hudHideTask?.cancel()
        hudHideTask = nil
        hud = nil
        gestureState.reset()
        player.defaultRate = Float(baseRate)
    }

    private func saveCurrentProgress() {
        guard items.indices.contains(currentIndex) else { return }
        if hasEnded || durationSeconds <= 1 || currentTime <= 1 || currentTime >= durationSeconds - 2 {
            savedPositions.removeValue(forKey: currentIndex)
        } else {
            savedPositions[currentIndex] = currentTime
        }
    }

    private func loadItem(at index: Int, resumeTime: Double?, autoPlay: Bool) {
        guard items.indices.contains(index) else { return }
        invalidateItemObservers()
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
        itemGeneration += 1
        let generation = itemGeneration
        let item = items[index]
        currentIndex = index

        let asset = AVURLAsset(url: item.streamURL, options: assetOptions(for: item))
        let playerItem = AVPlayerItem(asset: asset)
        observeItem(playerItem, generation: generation)

        let token = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: playerItem,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handlePlaybackEnded(generation: generation)
            }
        }
        endObserver = token

        currentTime = 0
        durationSeconds = 0
        bufferedProgress = 0
        errorMessage = nil
        hasEnded = false
        isLikelyToKeepUp = false
        pendingResumeTime = resumeTime

        player.replaceCurrentItem(with: playerItem)
        player.defaultRate = Float(effectiveRate)

        if autoPlay {
            activateAudioSession()
            playbackIntent = true
            isPlaying = true
            isBuffering = true
            player.play()
        } else {
            playbackIntent = false
            isPlaying = false
            isBuffering = false
            player.pause()
        }
    }

    private func handlePlaybackEnded(generation: Int) {
        guard generation == itemGeneration else { return }
        hasEnded = true
        isBuffering = false
        if autoNextEnabled, currentIndex + 1 < items.count {
            playNext()
        } else {
            playbackIntent = false
            isPlaying = false
        }
    }

    // MARK: - 倍速应用

    private func applyEffectiveRate() {
        let desired = Float(effectiveRate)
        player.defaultRate = desired
        guard playbackIntent, !hasEnded else { return }
        if abs(player.rate - desired) > 0.001 {
            player.rate = desired
        }
    }

    // MARK: - AVPlayer 观察

    private func observePlayerIfNeeded() {
        if playerObservation == nil {
            playerObservation = player.observe(\.timeControlStatus, options: [.initial, .new]) { [weak self] player, _ in
                let status = player.timeControlStatus
                let rate = player.rate
                Task { @MainActor [weak self] in
                    self?.handleTimeControlStatusChange(status, rate: rate)
                }
            }
        }
        if timeObserver == nil {
            let interval = CMTime(seconds: 0.25, preferredTimescale: 600)
            timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
                let seconds = time.seconds
                Task { @MainActor [weak self] in
                    self?.handlePeriodicTime(seconds)
                }
            }
        }
    }

    private func handleTimeControlStatusChange(_ status: AVPlayer.TimeControlStatus, rate: Float) {
        switch status {
        case .playing:
            isBuffering = false
            if playbackIntent {
                let desired = Float(effectiveRate)
                if abs(rate - desired) > 0.001, abs(player.rate - desired) > 0.001 {
                    player.rate = desired
                }
            }
        case .waitingToPlayAtSpecifiedRate:
            if playbackIntent {
                isBuffering = true
            }
        case .paused:
            refreshBuffering()
        @unknown default:
            break
        }
    }

    private func handlePeriodicTime(_ seconds: Double) {
        if seconds.isFinite, seconds >= 0 {
            currentTime = seconds
        }
        if let item = player.currentItem {
            let duration = item.duration.seconds
            if duration.isFinite, duration > 0 {
                durationSeconds = duration
            }
            if let range = item.loadedTimeRanges.last?.timeRangeValue {
                let end = range.start.seconds + range.duration.seconds
                if end.isFinite, durationSeconds > 0 {
                    bufferedProgress = min(max(end / durationSeconds, 0), 1)
                }
            }
        }
    }

    private func observeItem(_ item: AVPlayerItem, generation: Int) {
        let statusObservation = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
            let status = item.status
            let errorDescription = item.error?.localizedDescription
            Task { @MainActor [weak self] in
                self?.handleItemStatusChange(status, errorDescription: errorDescription, generation: generation)
            }
        }
        let keepUpObservation = item.observe(\.isPlaybackLikelyToKeepUp, options: [.initial, .new]) { [weak self] item, _ in
            let likely = item.isPlaybackLikelyToKeepUp
            Task { @MainActor [weak self] in
                guard let self, generation == self.itemGeneration else { return }
                self.isLikelyToKeepUp = likely
                self.refreshBuffering()
            }
        }
        let durationObservation = item.observe(\.duration, options: [.initial, .new]) { [weak self] item, _ in
            let seconds = item.duration.seconds
            Task { @MainActor [weak self] in
                guard let self, generation == self.itemGeneration else { return }
                self.updateDuration(seconds)
            }
        }
        itemObservations = [statusObservation, keepUpObservation, durationObservation]
    }

    private func invalidateItemObservers() {
        itemObservations.forEach { $0.invalidate() }
        itemObservations.removeAll()
    }

    private func handleItemStatusChange(_ status: AVPlayerItem.Status, errorDescription: String?, generation: Int) {
        guard generation == itemGeneration else { return }
        switch status {
        case .readyToPlay:
            errorMessage = nil
            if let resume = pendingResumeTime {
                pendingResumeTime = nil
                if resume > 0 {
                    seek(to: resume)
                }
            }
            updateDuration(player.currentItem?.duration.seconds ?? 0)
            refreshBuffering()
        case .failed:
            errorMessage = errorDescription ?? "播放失败"
            playbackIntent = false
            isPlaying = false
            isBuffering = false
        case .unknown:
            refreshBuffering()
        @unknown default:
            break
        }
    }

    private func updateDuration(_ seconds: Double) {
        guard seconds.isFinite, seconds > 0 else { return }
        durationSeconds = seconds
    }

    private func refreshBuffering() {
        guard playbackIntent, !hasEnded else {
            isBuffering = false
            return
        }
        switch player.timeControlStatus {
        case .waitingToPlayAtSpecifiedRate:
            isBuffering = true
        case .playing:
            isBuffering = false
        case .paused:
            isBuffering = player.currentItem?.status == .unknown
        @unknown default:
            isBuffering = false
        }
    }

    // MARK: - 资源与音频会话

    private func assetOptions(for item: PlaybackItem) -> [String: Any] {
        var headers = item.headers
        let hasCookieHeader = headers.keys.contains { $0.caseInsensitiveCompare("Cookie") == .orderedSame }
        if !hasCookieHeader {
            let cookies = HTTPCookieStorage.shared.cookies(for: item.streamURL) ?? []
            if !cookies.isEmpty {
                let cookieHeaders = HTTPCookie.requestHeaderFields(with: cookies)
                for (key, value) in cookieHeaders where headers[key] == nil {
                    headers[key] = value
                }
            }
        }
        return ["AVURLAssetHTTPHeaderFieldsKey": headers]
    }

    private func activateAudioSession() {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .moviePlayback)
            try session.setActive(true)
        } catch {
            // 音频会话配置失败不阻塞画面播放。
        }
    }

    private func observeAudioSessionIfNeeded() {
        guard sessionObservers.isEmpty else { return }
        let center = NotificationCenter.default
        let interruption = center.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] notification in
            let typeRaw = (notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? NSNumber)?.uintValue
            let optionsRaw = (notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? NSNumber)?.uintValue
            Task { @MainActor [weak self] in
                self?.handleInterruption(typeRawValue: typeRaw, optionsRawValue: optionsRaw)
            }
        }
        let routeChange = center.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] notification in
            let reasonRaw = (notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? NSNumber)?.uintValue
            Task { @MainActor [weak self] in
                self?.handleRouteChange(reasonRawValue: reasonRaw)
            }
        }
        sessionObservers = [interruption, routeChange]
    }

    private func handleInterruption(typeRawValue: UInt?, optionsRawValue: UInt?) {
        guard let typeRawValue, let type = AVAudioSession.InterruptionType(rawValue: typeRawValue) else { return }
        switch type {
        case .began:
            wasPlayingBeforeInterruption = playbackIntent
            if playbackIntent {
                playbackIntent = false
                isPlaying = false
                isBuffering = false
                player.pause()
            }
        case .ended:
            let options = optionsRawValue.flatMap { AVAudioSession.InterruptionOptions(rawValue: $0) }
            let shouldResume = options?.contains(.shouldResume) ?? false
            if wasPlayingBeforeInterruption && shouldResume {
                activateAudioSession()
                play()
            }
            wasPlayingBeforeInterruption = false
        @unknown default:
            break
        }
    }

    private func handleRouteChange(reasonRawValue: UInt?) {
        guard let reasonRawValue,
              let reason = AVAudioSession.RouteChangeReason(rawValue: reasonRawValue) else { return }
        if reason == .oldDeviceUnavailable {
            pause()
        }
    }

    // MARK: - HUD

    private func makeBoostingHUD(progress: Double) -> PlayerHUDContent {
        let clamped = min(max(progress, 0), 1)
        let rate = SpeedGestureState.boostRateMultiplier
        if clamped > 0.001 {
            return PlayerHUDContent(
                kind: .locking,
                rate: rate,
                progress: clamped,
                title: "\(Self.formatRate(rate)) 倍速播放中",
                hint: "下拉锁定倍速",
                icon: "arrow.down.circle.fill"
            )
        }
        return PlayerHUDContent(
            kind: .boosting,
            rate: rate,
            progress: 0,
            title: "\(Self.formatRate(rate)) 倍速播放中",
            hint: "松手取消 · 下拉锁定",
            icon: "speedometer"
        )
    }

    private func makeLockedHUD() -> PlayerHUDContent {
        let rate = SpeedGestureState.boostRateMultiplier
        return PlayerHUDContent(
            kind: .locked,
            rate: rate,
            progress: 0,
            title: "\(Self.formatRate(rate)) 已锁定",
            hint: "长按上滑解除",
            icon: "lock.fill"
        )
    }

    private func makeUnlockingHUD(progress: Double) -> PlayerHUDContent {
        let rate = SpeedGestureState.boostRateMultiplier
        let clamped = min(max(progress, 0), 1)
        return PlayerHUDContent(
            kind: .unlocking,
            rate: rate,
            progress: clamped,
            title: "\(Self.formatRate(rate)) 已锁定",
            hint: "上滑解除锁定",
            icon: "lock.fill"
        )
    }

    private func makeRestoredHUD(icon: String, hint: String) -> PlayerHUDContent {
        PlayerHUDContent(
            kind: .restored,
            rate: baseRate,
            progress: 0,
            title: "已恢复原速",
            hint: hint,
            icon: icon
        )
    }

    private func showHUD(_ content: PlayerHUDContent, autoHideAfter delay: Double? = nil) {
        hudHideTask?.cancel()
        hudHideTask = nil
        hud = content
        if let delay {
            scheduleHUDHide(after: delay)
        }
    }

    private func scheduleHUDHide(after delay: Double) {
        hudHideTask?.cancel()
        hudHideTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            self.hud = nil
            self.hudHideTask = nil
        }
    }

    private func hideHUD() {
        hudHideTask?.cancel()
        hudHideTask = nil
        hud = nil
    }

    private func triggerHaptic(_ style: UIImpactFeedbackGenerator.FeedbackStyle) {
        let generator = UIImpactFeedbackGenerator(style: style)
        generator.prepare()
        generator.impactOccurred()
    }
}

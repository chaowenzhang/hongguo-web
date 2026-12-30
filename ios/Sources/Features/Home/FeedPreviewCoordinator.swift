import AVFoundation
import OSLog
import SwiftUI
import UIKit

private let feedPreviewLog = Logger(subsystem: "com.chaowenzhang.hongguo", category: "FeedPreview")

/// 单个预览播放器槽位（最多 2 个：当前播放 + 下一张预热）。
@MainActor
private final class FeedPlayerSlot {
    let player: AVPlayer
    var seriesID: String?
    var item: AVPlayerItem?
    var isReady = false
    var prepareToken: UUID?
    var statusObs: NSKeyValueObservation?
    var endObs: NSObjectProtocol?
    var failedObs: NSObjectProtocol?
    var timeControlObs: NSKeyValueObservation?
    var prepareTask: Task<Void, Never>?
    var timeoutTask: Task<Void, Never>?

    init() {
        let p = AVPlayer()
        p.actionAtItemEnd = .none
        p.automaticallyWaitsToMinimizeStalling = false
        p.isMuted = false
        p.volume = 1.0
        p.defaultRate = 1.0
        player = p
    }

    func cleanupObservers() {
        statusObs?.invalidate()
        statusObs = nil
        if let endObs {
            NotificationCenter.default.removeObserver(endObs)
            self.endObs = nil
        }
        if let failedObs {
            NotificationCenter.default.removeObserver(failedObs)
            self.failedObs = nil
        }
    }

    func cancelTasks() {
        prepareTask?.cancel()
        prepareTask = nil
        timeoutTask?.cancel()
        timeoutTask = nil
    }

    func reset() {
        cancelTasks()
        prepareToken = nil
        player.pause()
        player.cancelPendingPrerolls()
        player.replaceCurrentItem(with: nil)
        cleanupObservers()
        seriesID = nil
        item = nil
        isReady = false
        player.isMuted = false
        player.volume = 1.0
    }
}

/// 首页信息流有声预览播放器：
/// - 2 个 AVPlayer 槽位：当前播放 + 下一张预热；切卡优先直接顶替已预热 item，近即时起播；
/// - /episodes 结果走 FeedEpisodeCache（内存 + 磁盘），并调用 /prewarm 预热服务端解密缓存；
/// - 默认有声（`.playback` + `.moviePlayback`，不使用 mixWithOthers），暂停/恢复/释放遵循首页可见性；
/// - 复用 PlayerHost 完全相同的取流路径：fetchEpisodes → 过滤非空 vid → streamURL(vid:) → streamHeaders + 全部 Cookie；
/// - 失败保留模糊封面兜底 + 重试入口并后台退避重试；6s 超时；focus/resume 重置失败。
@MainActor
final class FeedPreviewCoordinator: ObservableObject {
    static let shared = FeedPreviewCoordinator()

    @Published private(set) var currentPlayer: AVPlayer
    @Published private(set) var activeSeriesID: String?
    @Published private(set) var isReady = false
    @Published private(set) var failureText: String?
    @Published private(set) var failedSeriesID: String?

    private let slots: [FeedPlayerSlot]
    private var activeSlotIndex = 0
    private var focusTask: Task<Void, Never>?
    private var generation = 0
    private var currentSeriesID: String?
    private var shouldPlay = false
    private var isPaused = false
    private var consecutiveFailures = 0

    private let loadTimeout: TimeInterval = 6.0

    private var activeSlot: FeedPlayerSlot { slots[activeSlotIndex] }
    private var pendingSlot: FeedPlayerSlot { slots[1 - activeSlotIndex] }

    private init() {
        let s0 = FeedPlayerSlot()
        let s1 = FeedPlayerSlot()
        self.slots = [s0, s1]
        self.currentPlayer = s0.player
        for slot in [s0, s1] {
            slot.timeControlObs = slot.player.observe(\.timeControlStatus, options: [.new]) { [weak self] observed, _ in
                let status = observed.timeControlStatus
                let waiting = observed.reasonForWaitingToPlay?.rawValue ?? ""
                Task { @MainActor [weak self] in
                    self?.handleTimeControlStatus(status, waitingReason: waiting, player: observed)
                }
            }
        }
    }

    /// 带声预览：`.playback` + `.moviePlayback`，不混音压低自己。
    func configureAudioSession() {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .moviePlayback)
            try session.setActive(true)
        } catch {
            log("audio session configure failed: \(error.localizedDescription)")
        }
    }

    /// 切换到指定剧集预览。若下一张预热槽位已是该剧，直接顶替立即播放。
    func focus(seriesID: String, delay: Double = 0.12) {
        focusTask?.cancel()
        focusTask = nil
        generation += 1
        let gen = generation

        // 预热槽位命中：直接顶替当前槽位，零等待切卡
        if pendingSlot.seriesID == seriesID, pendingSlot.item != nil || pendingSlot.prepareTask != nil {
            let oldActive = activeSlot
            let promoted = pendingSlot
            activeSlotIndex = 1 - activeSlotIndex
            currentPlayer = promoted.player
            oldActive.reset()
            failureText = nil
            failedSeriesID = nil
            consecutiveFailures = 0
            currentSeriesID = seriesID
            activeSeriesID = seriesID
            shouldPlay = true
            isPaused = false
            configureAudioSession()
            promoted.timeoutTask?.cancel()
            promoted.timeoutTask = nil
            if promoted.isReady {
                isReady = true
                startPlayback(slot: promoted, seriesID: seriesID, reason: "promoted-preloaded")
            } else {
                isReady = false
                startTimeout(seriesID: seriesID, slot: promoted, generation: gen)
            }
            log("focus promoted pending series=\(seriesID) ready=\(promoted.isReady) hasItem=\(promoted.item != nil)")
            return
        }

        // 未命中：切换到另一槽位并释放旧当前 item / 旧预热
        let oldActive = activeSlot
        let newActive = pendingSlot
        let releasedPreload = newActive.seriesID
        newActive.reset()
        oldActive.reset()
        activeSlotIndex = 1 - activeSlotIndex
        currentPlayer = newActive.player
        newActive.seriesID = seriesID
        newActive.player.isMuted = false
        newActive.player.volume = 1.0
        failureText = nil
        failedSeriesID = nil
        consecutiveFailures = 0
        currentSeriesID = seriesID
        activeSeriesID = seriesID
        shouldPlay = true
        isPaused = false
        isReady = false
        configureAudioSession()
        log("focus series=\(seriesID) delay=\(delay) releasedPreload=\(releasedPreload ?? "-")")
        scheduleActiveLoad(seriesID: seriesID, slot: newActive, generation: gen, delay: delay)
    }

    /// 手动重试当前卡片预览。
    func retry(seriesID: String) {
        log("manual retry series=\(seriesID)")
        focus(seriesID: seriesID, delay: 0)
    }

    /// 后台/全屏/弹层时暂停并释放下一张预热；保留当前 item 以便快速恢复。
    func pause() {
        shouldPlay = false
        isPaused = true
        focusTask?.cancel()
        focusTask = nil
        activeSlot.timeoutTask?.cancel()
        activeSlot.timeoutTask = nil
        activeSlot.player.pause()
        let pending = pendingSlot
        if pending.seriesID != nil || pending.item != nil || pending.prepareTask != nil {
            log("release preload series=\(pending.seriesID ?? "-") on pause")
            pending.reset()
        }
        log("pause series=\(currentSeriesID ?? "-")")
    }

    /// 回到首页/前台且当前卡片仍可见时恢复带声播放；未就绪则重新尝试。
    func resumeCurrent(seriesID: String) {
        isPaused = false
        configureAudioSession()
        if activeSeriesID == seriesID, activeSlot.seriesID == seriesID, isReady, activeSlot.item != nil {
            shouldPlay = true
            activeSlot.player.isMuted = false
            activeSlot.player.volume = 1.0
            activeSlot.player.play()
            log("resume playing series=\(seriesID) muted=\(activeSlot.player.isMuted)")
        } else {
            focus(seriesID: seriesID, delay: 0.08)
        }
    }

    /// 离开首页或切换分类时彻底释放两个播放器槽位。
    func stop(clearHistory: Bool = true) {
        focusTask?.cancel()
        focusTask = nil
        generation += 1
        activeSlot.reset()
        pendingSlot.reset()
        isReady = false
        activeSeriesID = nil
        currentSeriesID = nil
        shouldPlay = false
        isPaused = false
        failureText = nil
        failedSeriesID = nil
        consecutiveFailures = 0
        log("stop")
        if clearHistory {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    /// 预取下一张卡片：仅使用 pending 槽位，快速滑动时取消过期预热。
    func preload(seriesID: String) {
        guard shouldPlay, !isPaused, !seriesID.isEmpty, seriesID != currentSeriesID else { return }
        let slot = pendingSlot
        if slot.seriesID == seriesID, slot.item != nil || slot.prepareTask != nil { return }
        slot.reset()
        slot.seriesID = seriesID
        slot.player.isMuted = true
        slot.player.volume = 0
        let token = UUID()
        slot.prepareToken = token
        log("preload start series=\(seriesID)")
        slot.prepareTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.preparePreload(seriesID: seriesID, slot: slot, token: token)
        }
    }

    // MARK: - Active load

    private func scheduleActiveLoad(seriesID: String, slot: FeedPlayerSlot, generation gen: Int, delay: Double) {
        focusTask?.cancel()
        focusTask = Task { @MainActor [weak self] in
            if delay > 0 {
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            }
            guard !Task.isCancelled, let self else { return }
            guard self.generation == gen, self.currentSeriesID == seriesID, self.activeSlot === slot, self.shouldPlay, !self.isPaused else { return }
            await self.loadActive(seriesID: seriesID, slot: slot, generation: gen)
        }
    }

    private func loadActive(seriesID: String, slot: FeedPlayerSlot, generation gen: Int) async {
        guard gen == generation, currentSeriesID == seriesID, activeSlot === slot, shouldPlay, !isPaused else { return }
        let startedAt = Date()
        log("load start series=\(seriesID) gen=\(gen)")
        startTimeout(seriesID: seriesID, slot: slot, generation: gen)

        do {
            // 与 PlayerHost 一致：不要求 Keychain token 非空；APIClient 自动带可用 Bearer + URLSession Cookie。
            let baseURL = APIClient.shared.baseURL
            let cookies = (HTTPCookieStorage.shared.cookies(for: baseURL) ?? [])
                .filter { $0.name == KeychainStore.sessionCookieName }
            log("load auth series=\(seriesID) hg_session_for_base=\(cookies.count)")

            let resp = try await episodesForPreview(seriesID: seriesID)
            guard !Task.isCancelled, gen == generation, currentSeriesID == seriesID, activeSlot === slot, shouldPlay, !isPaused else { return }
            let playable = resp.episodes.filter { !$0.vid.isEmpty }
            log("load episodes series=\(seriesID) total=\(resp.episodes.count) playable=\(playable.count) elapsed=\(String(format: "%.2f", Date().timeIntervalSince(startedAt)))s")
            guard let episode = playable.first else {
                handleActiveFailure(seriesID: seriesID, slot: slot, generation: gen, reason: "暂无可播剧集")
                return
            }
            guard let url = APIClient.shared.streamURL(vid: episode.vid) else {
                handleActiveFailure(seriesID: seriesID, slot: slot, generation: gen, reason: "取流地址无效")
                return
            }
            let headers = assetHeaders(for: url)
            log("load stream series=\(seriesID) ep=\(episode.index) vid=\(episode.vid) headerKeys=\(headers.keys.sorted().joined(separator: ","))")
            Task { _ = try? await APIClient.shared.prewarm(vid: episode.vid, quality: "best") }

            let item = makeItem(url: url, headers: headers)
            installObservers(for: item, slot: slot, seriesID: seriesID)
            slot.item = item
            slot.isReady = false
            slot.player.isMuted = false
            slot.player.volume = 1.0
            slot.player.replaceCurrentItem(with: item)
            log("load item replaced series=\(seriesID) initialStatus=\(item.status.rawValue) elapsed=\(String(format: "%.2f", Date().timeIntervalSince(startedAt)))s")
            if item.status == .readyToPlay {
                handleActiveStatus(.readyToPlay, errorText: "", item: item, seriesID: seriesID)
            }
        } catch is CancellationError {
            log("load cancelled series=\(seriesID)")
            return
        } catch let error as APIError {
            guard gen == generation, currentSeriesID == seriesID, activeSlot === slot else { return }
            log("load APIError series=\(seriesID) \(describeAPIError(error))")
            switch error {
            case .unauthorized:
                handleActiveFailure(seriesID: seriesID, slot: slot, generation: gen, reason: "登录已过期")
            case .http(let status, let detail):
                handleActiveFailure(seriesID: seriesID, slot: slot, generation: gen, reason: shortReason(status: status, detail: detail))
            case .network:
                handleActiveFailure(seriesID: seriesID, slot: slot, generation: gen, reason: "网络异常")
            case .decoding:
                handleActiveFailure(seriesID: seriesID, slot: slot, generation: gen, reason: "数据解析失败")
            case .invalidURL:
                handleActiveFailure(seriesID: seriesID, slot: slot, generation: gen, reason: "地址无效")
            case .server:
                handleActiveFailure(seriesID: seriesID, slot: slot, generation: gen, reason: "加载失败")
            }
        } catch {
            guard gen == generation, currentSeriesID == seriesID, activeSlot === slot else { return }
            log("load failed series=\(seriesID) error=\(error.localizedDescription)")
            handleActiveFailure(seriesID: seriesID, slot: slot, generation: gen, reason: shortReason(for: error))
        }
    }

    // MARK: - Pending preload

    private func preparePreload(seriesID: String, slot: FeedPlayerSlot, token: UUID) async {
        let startedAt = Date()
        do {
            let resp = try await episodesForPreview(seriesID: seriesID)
            guard !Task.isCancelled, slot.prepareToken == token, slot.seriesID == seriesID, shouldPlay, !isPaused else { return }
            guard let episode = resp.episodes.first(where: { !$0.vid.isEmpty }),
                  let url = APIClient.shared.streamURL(vid: episode.vid) else {
                log("preload no playable series=\(seriesID)")
                slot.prepareTask = nil
                if slot === activeSlot {
                    handleActiveFailure(seriesID: seriesID, slot: slot, generation: generation, reason: "暂无可播剧集")
                }
                return
            }
            Task { _ = try? await APIClient.shared.prewarm(vid: episode.vid, quality: "best") }
            let headers = assetHeaders(for: url)
            let item = makeItem(url: url, headers: headers)
            installObservers(for: item, slot: slot, seriesID: seriesID)
            slot.item = item
            slot.isReady = false
            let isActive = slot === activeSlot
            slot.player.isMuted = !isActive
            slot.player.volume = isActive ? 1.0 : 0.0
            if isActive { configureAudioSession() }
            slot.player.replaceCurrentItem(with: item)
            if !isActive {
                // 预热：开始缓冲首段但不播放（pending 槽位静音、不绑定 layer）
                slot.player.prerollAtRate(1.0, completionHandler: nil)
            }
            slot.prepareTask = nil
            log("preload item attached series=\(seriesID) ep=\(episode.index) vid=\(episode.vid) active=\(isActive) elapsed=\(String(format: "%.2f", Date().timeIntervalSince(startedAt)))s")
            if isActive, item.status == .readyToPlay {
                handleActiveStatus(.readyToPlay, errorText: "", item: item, seriesID: seriesID)
            }
        } catch is CancellationError {
            log("preload cancelled series=\(seriesID)")
        } catch {
            log("preload failed series=\(seriesID) error=\(error.localizedDescription)")
            slot.prepareTask = nil
            if slot === activeSlot, slot.seriesID == seriesID {
                handleActiveFailure(seriesID: seriesID, slot: slot, generation: generation, reason: shortReason(for: error))
            }
        }
    }

    private func episodesForPreview(seriesID: String) async throws -> HGEpisodesResponse {
        let baseURL = APIClient.shared.baseURL
        let userID = SessionStore.shared.user?.id ?? ""
        if let cached = FeedEpisodeCache.shared.response(seriesID: seriesID, baseURL: baseURL, userID: userID) {
            log("episodes cache hit series=\(seriesID) episodes=\(cached.episodes.count)")
            return cached
        }
        let resp = try await APIClient.shared.fetchEpisodes(seriesID: seriesID)
        FeedEpisodeCache.shared.store(resp, seriesID: seriesID, baseURL: baseURL, userID: userID)
        log("episodes fetched series=\(seriesID) episodes=\(resp.episodes.count)")
        return resp
    }

    private func makeItem(url: URL, headers: [String: String]) -> AVPlayerItem {
        let asset = AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
        let item = AVPlayerItem(asset: asset)
        item.preferredForwardBufferDuration = 2.0
        return item
    }

    /// 与 PlayerViewModel.assetOptions 完全一致：streamHeaders 缺 Cookie 时合并全部 Cookie。
    private func assetHeaders(for url: URL) -> [String: String] {
        var headers = APIClient.shared.streamHeaders(for: url)
        let hasCookieHeader = headers.keys.contains { $0.caseInsensitiveCompare("Cookie") == .orderedSame }
        if !hasCookieHeader {
            let cookies = HTTPCookieStorage.shared.cookies(for: url) ?? []
            if !cookies.isEmpty {
                let cookieHeaders = HTTPCookie.requestHeaderFields(with: cookies)
                for (key, value) in cookieHeaders where headers[key] == nil {
                    headers[key] = value
                }
            }
        }
        return headers
    }

    // MARK: - Item observers & status

    private func installObservers(for item: AVPlayerItem, slot: FeedPlayerSlot, seriesID: String) {
        slot.statusObs?.invalidate()
        if let endObs = slot.endObs {
            NotificationCenter.default.removeObserver(endObs)
            slot.endObs = nil
        }
        if let failedObs = slot.failedObs {
            NotificationCenter.default.removeObserver(failedObs)
            slot.failedObs = nil
        }
        slot.statusObs = item.observe(\.status, options: [.new]) { [weak self, weak slot] observed, _ in
            let status = observed.status
            let errorText = observed.error?.localizedDescription ?? ""
            Task { @MainActor [weak self, weak slot] in
                guard let self, let slot else { return }
                self.handleSlotStatus(status, errorText: errorText, item: observed, slot: slot, seriesID: seriesID)
            }
        }
        slot.endObs = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self, weak slot] _ in
            Task { @MainActor [weak self, weak slot] in
                guard let self, let slot else { return }
                guard slot === self.activeSlot, slot.seriesID == self.currentSeriesID, slot.item === item else { return }
                self.loopCurrent()
            }
        }
        slot.failedObs = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemFailedToPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self, weak slot] note in
            let err = (note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error)?.localizedDescription ?? "unknown"
            Task { @MainActor [weak self, weak slot] in
                guard let self, let slot else { return }
                self.handleFailedToPlayToEnd(errorText: err, item: item, slot: slot, seriesID: seriesID)
            }
        }
    }

    private func handleSlotStatus(_ status: AVPlayerItem.Status, errorText: String, item: AVPlayerItem, slot: FeedPlayerSlot, seriesID: String) {
        guard slot.item === item, slot.seriesID == seriesID else { return }
        if slot === activeSlot {
            handleActiveStatus(status, errorText: errorText, item: item, seriesID: seriesID)
        } else if slot === pendingSlot {
            switch status {
            case .readyToPlay:
                slot.isReady = true
                log("preload ready series=\(seriesID)")
            case .failed:
                log("preload item failed series=\(seriesID) \(describeItemError(item))")
                slot.reset()
            case .unknown:
                break
            @unknown default:
                break
            }
        }
    }

    private func handleActiveStatus(_ status: AVPlayerItem.Status, errorText: String, item: AVPlayerItem, seriesID: String) {
        guard seriesID == currentSeriesID, activeSlot.item === item else { return }
        log("item status=\(status.rawValue) series=\(seriesID) error=\(errorText)")
        switch status {
        case .readyToPlay:
            activeSlot.timeoutTask?.cancel()
            activeSlot.timeoutTask = nil
            guard shouldPlay, !isPaused else { return }
            startPlayback(slot: activeSlot, seriesID: seriesID, reason: "ready")
        case .failed:
            let detail = describeItemError(item)
            log("item failed detail series=\(seriesID) \(detail)")
            handleActiveFailure(seriesID: seriesID, slot: activeSlot, generation: generation, reason: itemFailureReason(item))
        case .unknown:
            break
        @unknown default:
            break
        }
    }

    private func startPlayback(slot: FeedPlayerSlot, seriesID: String, reason: String) {
        guard slot === activeSlot, slot.seriesID == seriesID, shouldPlay, !isPaused else { return }
        configureAudioSession()
        isReady = true
        slot.isReady = true
        activeSeriesID = seriesID
        failureText = nil
        failedSeriesID = nil
        consecutiveFailures = 0
        slot.player.isMuted = false
        slot.player.volume = 1.0
        slot.player.playImmediately(atRate: 1.0)
        log("play series=\(seriesID) reason=\(reason) muted=\(slot.player.isMuted) volume=\(slot.player.volume)")
    }

    private func handleFailedToPlayToEnd(errorText: String, item: AVPlayerItem, slot: FeedPlayerSlot, seriesID: String) {
        guard slot.item === item, slot.seriesID == seriesID else { return }
        let detail = describeItemError(item)
        log("failedToPlayToEnd series=\(seriesID) error=\(errorText) \(detail)")
        if slot === activeSlot {
            handleActiveFailure(seriesID: seriesID, slot: slot, generation: generation, reason: itemFailureReason(item))
        } else {
            slot.reset()
        }
    }

    private func handleTimeControlStatus(_ status: AVPlayer.TimeControlStatus, waitingReason: String, player: AVPlayer) {
        guard player === currentPlayer else { return }
        log("timeControl=\(status.rawValue) waiting=\(waitingReason) series=\(currentSeriesID ?? "-") ready=\(isReady)")
        guard shouldPlay, !isPaused, let sid = currentSeriesID else { return }
        if status == .playing {
            if !isReady {
                isReady = true
                activeSeriesID = sid
            }
            if failureText != nil {
                failureText = nil
                failedSeriesID = nil
            }
        }
    }

    private func startTimeout(seriesID: String, slot: FeedPlayerSlot, generation gen: Int) {
        slot.timeoutTask?.cancel()
        let timeout = loadTimeout
        slot.timeoutTask = Task { @MainActor [weak self, weak slot] in
            try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
            guard !Task.isCancelled, let self, let slot else { return }
            guard self.generation == gen, self.currentSeriesID == seriesID, self.activeSlot === slot, !self.isReady else { return }
            self.log("timeout series=\(seriesID) after \(timeout)s")
            self.handleActiveFailure(seriesID: seriesID, slot: slot, generation: gen, reason: "加载超时")
        }
    }

    private func handleActiveFailure(seriesID: String, slot: FeedPlayerSlot, generation gen: Int, reason: String) {
        guard gen == generation, currentSeriesID == seriesID, activeSlot === slot, slot.seriesID == seriesID else { return }
        log("failure series=\(seriesID) reason=\(reason) count=\(consecutiveFailures + 1) playerError=\(slot.player.error?.localizedDescription ?? "-") item=\(describeItemError(slot.item))")
        focusTask?.cancel()
        focusTask = nil
        slot.cancelTasks()
        slot.player.pause()
        slot.player.cancelPendingPrerolls()
        slot.player.replaceCurrentItem(with: nil)
        slot.cleanupObservers()
        slot.item = nil
        slot.isReady = false
        isReady = false
        activeSeriesID = seriesID
        guard shouldPlay, !isPaused else { return }
        consecutiveFailures += 1
        failureText = reason
        failedSeriesID = seriesID
        let delay = retryDelay(for: consecutiveFailures)
        log("retry scheduled series=\(seriesID) delay=\(delay)s")
        scheduleActiveLoad(seriesID: seriesID, slot: slot, generation: gen, delay: delay)
    }

    private func retryDelay(for count: Int) -> Double {
        switch count {
        case 1: return 1.0
        case 2: return 2.0
        case 3: return 4.0
        case 4: return 8.0
        default: return 15.0
        }
    }

    private func loopCurrent() {
        let slot = activeSlot
        guard shouldPlay, isReady, slot.item != nil, slot === activeSlot else { return }
        slot.player.seek(to: .zero)
        slot.player.play()
        log("loop series=\(currentSeriesID ?? "-")")
    }

    // MARK: - Error descriptions

    private func shortReason(for error: Error) -> String {
        if let apiError = error as? APIError {
            switch apiError {
            case .unauthorized: return "登录已过期"
            case .http(let status, _): return shortReason(status: status, detail: "")
            case .network: return "网络异常"
            case .invalidURL: return "地址无效"
            case .decoding: return "数据解析失败"
            case .server: return "加载失败"
            }
        }
        return "加载失败"
    }

    private func shortReason(status: Int, detail: String) -> String {
        switch status {
        case 401: return "登录已过期"
        case 403: return "访问被拒绝（403）"
        case 404: return "内容不存在（404）"
        case 429: return "请求过于频繁（429）"
        case 500...599: return "服务暂不可用（\(status)）"
        default: return "服务错误（\(status)）"
        }
    }

    private func describeAPIError(_ error: APIError) -> String {
        switch error {
        case .unauthorized:
            return "unauthorized(401)"
        case .http(let status, let detail):
            return "http(status=\(status), detail=\(detail))"
        case .server(let message):
            return "server(\(message))"
        case .network:
            return "network"
        case .decoding:
            return "decoding"
        case .invalidURL:
            return "invalidURL"
        }
    }

    private func describeItemError(_ item: AVPlayerItem?) -> String {
        guard let item else { return "item=nil" }
        let ns = item.error as NSError?
        var parts: [String] = [
            "domain=\(ns?.domain ?? "-")",
            "code=\(ns?.code ?? 0)",
            "desc=\(ns?.localizedDescription ?? "-")"
        ]
        if let underlying = ns?.userInfo[NSUnderlyingErrorKey] as? NSError {
            parts.append("underlying=\(underlying.domain)(\(underlying.code)):\(underlying.localizedDescription)")
        }
        if let event = item.errorLog()?.events.last {
            parts.append("httpStatus=\(event.errorStatusCode)")
            parts.append("errDomain=\(event.errorDomain ?? "-")")
            parts.append("comment=\(event.errorComment ?? "-")")
            parts.append("uri=\(event.uri ?? "-")")
        }
        return parts.joined(separator: " ")
    }

    private func itemFailureReason(_ item: AVPlayerItem?) -> String {
        if let status = item?.errorLog()?.events.last?.errorStatusCode, status > 0 {
            switch status {
            case 401: return "视频源鉴权失败（401）"
            case 403: return "视频源拒绝访问（403）"
            case 404: return "视频源不存在（404）"
            case 429: return "视频源限流（429）"
            case 500...599: return "视频源暂不可用（\(status)）"
            default: return "视频加载失败（\(status)）"
            }
        }
        return "视频加载失败"
    }

    private func log(_ message: String) {
        feedPreviewLog.info("\(message, privacy: .public)")
    }
}

/// 首页卡片里的 AVPlayerLayer 视图（不响应交互，手势交给 SwiftUI 卡片/按钮）。
final class FeedPlayerLayerUIView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
}

struct FeedVideoLayer: UIViewRepresentable {
    let player: AVPlayer

    func makeUIView(context: Context) -> FeedPlayerLayerUIView {
        let view = FeedPlayerLayerUIView()
        view.backgroundColor = .clear
        view.clipsToBounds = true
        view.isUserInteractionEnabled = false
        view.playerLayer.videoGravity = .resizeAspectFill
        view.playerLayer.backgroundColor = UIColor.clear.cgColor
        view.playerLayer.player = player
        return view
    }

    func updateUIView(_ uiView: FeedPlayerLayerUIView, context: Context) {
        if uiView.playerLayer.player !== player {
            uiView.playerLayer.player = player
        }
    }

    static func dismantleUIView(_ uiView: FeedPlayerLayerUIView, coordinator: ()) {
        uiView.playerLayer.player = nil
    }
}

import AVFoundation
import SwiftUI
import UIKit

/// 首页信息流静音预览播放器：全首页最多 1 个 AVPlayer，仅当前可见卡片加载并播放首集。
/// - 静音 + `.ambient` 音频会话，不打断用户正在播放的音乐；
/// - 卡片切换先暂停并释放旧 item，再防抖拉取播放信息；
/// - 会话 token/cookie 未就绪或 401 不写入失败缓存，短暂重试；
/// - 加载超时 7s、失败有限重试（0.8s / 1.6s / 8s 退避），重新进入卡片时重置重试；
/// - 失败/无片源静默回退纯深色占位；离开首页或切到后台暂停。
@MainActor
final class FeedPreviewCoordinator: ObservableObject {
    static let shared = FeedPreviewCoordinator()

    let player: AVPlayer
    @Published private(set) var activeSeriesID: String?
    @Published private(set) var isReady = false

    private var focusTask: Task<Void, Never>?
    private var timeoutTask: Task<Void, Never>?
    private var statusObservation: NSKeyValueObservation?
    private var endObserver: NSObjectProtocol?
    private var generation = 0
    private var currentSeriesID: String?
    private var shouldPlay = false
    private var isPaused = false
    private var failureCount: [String: Int] = [:]
    private var authRetryCount = 0

    private let loadTimeout: TimeInterval = 7.0
    private let maxAuthRetries = 2

    private init() {
        let p = AVPlayer()
        p.isMuted = true
        p.actionAtItemEnd = .none
        p.automaticallyWaitsToMinimizeStalling = true
        self.player = p
    }

    /// 首页预览使用 ambient + mixWithOthers，保证不抢占/打断音乐；与全屏播放器的 .playback 切换。
    func configureAmbientSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.ambient, options: [.mixWithOthers])
        try? session.setActive(true)
    }

    /// 防抖后切换到指定剧集预览（先停掉旧内容，避免滑走仍解码）。
    func focus(seriesID: String, delay: Double = 0.35) {
        focusTask?.cancel()
        focusTask = nil
        generation += 1
        let gen = generation

        // 停止旧播放并释放旧 item（切走立即暂停/释放）
        pauseAndDetachItem()

        // 重新进入/切回同一项时允许再次尝试，不做永久负缓存
        failureCount.removeValue(forKey: seriesID)
        authRetryCount = 0

        currentSeriesID = seriesID
        activeSeriesID = seriesID
        shouldPlay = true
        isPaused = false

        focusTask = Task { @MainActor [weak self] in
            if delay > 0 {
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            }
            guard !Task.isCancelled, let self else { return }
            guard self.generation == gen, self.currentSeriesID == seriesID, self.shouldPlay else { return }
            await self.load(seriesID: seriesID, generation: gen)
        }
    }

    /// 后台/全屏播放器/切 Tab 时暂停，保留当前 item 便于返回恢复。
    func pause() {
        shouldPlay = false
        isPaused = true
        focusTask?.cancel()
        focusTask = nil
        timeoutTask?.cancel()
        timeoutTask = nil
        player.pause()
    }

    /// 回到首页/前台且当前卡片仍可见时恢复预览；未就绪或失败过则重新尝试。
    func resumeCurrent(seriesID: String) {
        isPaused = false
        configureAmbientSession()
        if activeSeriesID == seriesID, isReady, player.currentItem != nil {
            shouldPlay = true
            player.isMuted = true
            player.play()
        } else {
            focus(seriesID: seriesID, delay: 0.1)
        }
    }

    /// 离开首页或切换分类时彻底释放播放器与 item。
    func stop(clearHistory: Bool = true) {
        focusTask?.cancel()
        focusTask = nil
        timeoutTask?.cancel()
        timeoutTask = nil
        generation += 1
        player.pause()
        player.replaceCurrentItem(with: nil)
        cleanupObservers()
        isReady = false
        activeSeriesID = nil
        currentSeriesID = nil
        shouldPlay = false
        isPaused = false
        if clearHistory {
            failureCount.removeAll()
            authRetryCount = 0
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    private func pauseAndDetachItem() {
        timeoutTask?.cancel()
        timeoutTask = nil
        player.pause()
        player.replaceCurrentItem(with: nil)
        cleanupObservers()
        isReady = false
    }

    private func cleanupObservers() {
        statusObservation?.invalidate()
        statusObservation = nil
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
    }

    private func load(seriesID: String, generation gen: Int) async {
        // 冷启动时先确认会话 token 与 Cookie 已就绪，未就绪不写负缓存，稍后重试
        let token = await KeychainStore.shared.loadToken()
        guard !Task.isCancelled, gen == generation, currentSeriesID == seriesID, shouldPlay else { return }
        guard let token, !token.isEmpty else {
            handleAuthNotReady(seriesID: seriesID, generation: gen)
            return
        }
        await KeychainStore.shared.restoreCookies(baseURL: APIClient.shared.baseURL)
        guard !Task.isCancelled, gen == generation, currentSeriesID == seriesID, shouldPlay else { return }

        do {
            let info = try await APIClient.shared.fetchPlayInfo(seriesID: seriesID, episodeIndex: nil, quality: "best")
            guard !Task.isCancelled, gen == generation, currentSeriesID == seriesID, shouldPlay else { return }
            guard let url = info.streamURL, url.scheme?.lowercased() == "https" else {
                handleLoadFailure(seriesID: seriesID, generation: gen)
                return
            }
            var headers = APIClient.shared.streamHeaders(for: url)
            if headers["Cookie"] == nil {
                let cookies = HTTPCookieStorage.shared.cookies(for: url) ?? []
                if !cookies.isEmpty {
                    headers["Cookie"] = HTTPCookie.requestHeaderFields(with: cookies)["Cookie"]
                }
            }
            let asset = AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
            let item = AVPlayerItem(asset: asset)
            configureAmbientSession()

            statusObservation = item.observe(\.status, options: [.new]) { [weak self] observed, _ in
                let status = observed.status
                Task { @MainActor [weak self] in
                    self?.handleStatus(status, generation: gen)
                }
            }
            endObserver = NotificationCenter.default.addObserver(
                forName: .AVPlayerItemDidPlayToEndTime,
                object: item,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.loopCurrent()
                }
            }
            player.isMuted = true
            player.replaceCurrentItem(with: item)
            startTimeout(seriesID: seriesID, generation: gen)
            if item.status == .readyToPlay {
                handleStatus(.readyToPlay, generation: gen)
            }
        } catch is CancellationError {
            return
        } catch APIError.unauthorized {
            handleAuthNotReady(seriesID: seriesID, generation: gen)
        } catch {
            guard gen == generation, currentSeriesID == seriesID else { return }
            handleLoadFailure(seriesID: seriesID, generation: gen)
        }
    }

    private func startTimeout(seriesID: String, generation gen: Int) {
        timeoutTask?.cancel()
        timeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(loadTimeout * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            guard self.generation == gen, self.currentSeriesID == seriesID, !self.isReady else { return }
            self.handleLoadFailure(seriesID: seriesID, generation: gen)
        }
    }

    private func handleStatus(_ status: AVPlayerItem.Status, generation gen: Int) {
        guard gen == generation, currentSeriesID != nil else { return }
        switch status {
        case .readyToPlay:
            timeoutTask?.cancel()
            timeoutTask = nil
            guard shouldPlay, !isPaused else { return }
            configureAmbientSession()
            isReady = true
            if let sid = currentSeriesID { activeSeriesID = sid }
            player.isMuted = true
            player.play()
        case .failed:
            if let sid = currentSeriesID { handleLoadFailure(seriesID: sid, generation: gen) }
        case .unknown:
            break
        @unknown default:
            break
        }
    }

    private func handleAuthNotReady(seriesID: String, generation gen: Int) {
        guard gen == generation, currentSeriesID == seriesID else { return }
        pauseAndDetachItem()
        activeSeriesID = seriesID
        guard shouldPlay, !isPaused else { return }
        authRetryCount += 1
        if authRetryCount <= maxAuthRetries {
            scheduleRetry(seriesID: seriesID, generation: gen, delay: 1.5)
        } else {
            // 不记录失败次数；下次 focus/前台恢复/重新进入会再次尝试
            shouldPlay = false
            activeSeriesID = nil
        }
    }

    private func handleLoadFailure(seriesID: String, generation gen: Int) {
        guard gen == generation, currentSeriesID == seriesID else { return }
        pauseAndDetachItem()
        activeSeriesID = seriesID
        guard shouldPlay, !isPaused else { return }
        let count = (failureCount[seriesID] ?? 0) + 1
        failureCount[seriesID] = count
        let delay: Double?
        if count <= 2 {
            delay = 0.8 * Double(count)
        } else if count == 3 {
            delay = 8.0
        } else {
            delay = nil
        }
        if let delay {
            scheduleRetry(seriesID: seriesID, generation: gen, delay: delay)
        } else {
            shouldPlay = false
            activeSeriesID = nil
        }
    }

    private func scheduleRetry(seriesID: String, generation gen: Int, delay: Double) {
        focusTask?.cancel()
        focusTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            guard self.generation == gen, self.currentSeriesID == seriesID, self.shouldPlay, !self.isPaused else { return }
            await self.load(seriesID: seriesID, generation: gen)
        }
    }

    private func loopCurrent() {
        guard shouldPlay, isReady, player.currentItem != nil else { return }
        player.seek(to: .zero)
        player.play()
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

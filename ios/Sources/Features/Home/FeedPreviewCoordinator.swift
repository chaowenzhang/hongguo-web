import AVFoundation
import OSLog
import SwiftUI
import UIKit

private let feedPreviewLog = Logger(subsystem: "com.chaowenzhang.hongguo", category: "FeedPreview")

/// 首页信息流有声预览播放器：全首页仅 1 个 AVPlayer（稳定单播放器架构），仅当前可见卡片播放首集。
/// - 复用全屏播放器完全相同的取流路径：fetchEpisodes → 过滤非空 vid → streamURL(vid:) → streamHeaders + 全部 Cookie；
/// - 带声 `.playback` + `.moviePlayback`（不使用 mixWithOthers），暂停/恢复由首页可见性控制；
/// - /episodes 走 FeedEpisodeCache（内存 + 磁盘），下一张只预取 /episodes + /prewarm，不引入第二播放器/preroll；
/// - 失败后保留模糊封面兜底并在后台按 1s/2s/4s/8s/15s 退避持续重试，不进入永久失败态；
/// - 6s 总加载超时，focus/resume 重置失败状态；离开首页/切后台暂停并释放 item。
@MainActor
final class FeedPreviewCoordinator: ObservableObject {
    static let shared = FeedPreviewCoordinator()

    let player: AVPlayer
    @Published private(set) var activeSeriesID: String?
    @Published private(set) var isReady = false
    @Published private(set) var failureText: String?
    @Published private(set) var failedSeriesID: String?

    private var focusTask: Task<Void, Never>?
    private var timeoutTask: Task<Void, Never>?
    private var statusObservation: NSKeyValueObservation?
    private var timeControlObservation: NSKeyValueObservation?
    private var endObserver: NSObjectProtocol?
    private var failedToEndObserver: NSObjectProtocol?
    private var generation = 0
    private var currentSeriesID: String?
    private var shouldPlay = false
    private var isPaused = false
    private var consecutiveFailures = 0
    private var preloadTask: Task<Void, Never>?
    private var preloadInFlight: String?

    private let loadTimeout: TimeInterval = 6.0

    private init() {
        let p = AVPlayer()
        p.isMuted = false
        p.volume = 1.0
        p.actionAtItemEnd = .none
        p.automaticallyWaitsToMinimizeStalling = true
        self.player = p
        timeControlObservation = p.observe(\.timeControlStatus, options: [.new]) { [weak self] observed, _ in
            let status = observed.timeControlStatus
            let waiting = observed.reasonForWaitingToPlay?.rawValue ?? ""
            Task { @MainActor [weak self] in
                self?.handleTimeControlStatus(status, waitingReason: waiting)
            }
        }
    }

    /// 带声预览：`.playback` + `.moviePlayback`，不使用 mixWithOthers。
    func configureAudioSession() {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .moviePlayback)
            try session.setActive(true)
        } catch {
            log("audio session configure failed: \(error.localizedDescription)")
        }
    }

    /// 切换到指定剧集预览（先释放旧 item，避免滑走仍解码）。
    func focus(seriesID: String, delay: Double = 0.35) {
        if preloadInFlight == seriesID {
            preloadTask?.cancel()
            preloadTask = nil
            preloadInFlight = nil
        }
        pauseAndDetachItem()
        player.isMuted = false
        player.volume = 1.0
        failureText = nil
        failedSeriesID = nil
        consecutiveFailures = 0
        currentSeriesID = seriesID
        activeSeriesID = seriesID
        shouldPlay = true
        isPaused = false
        log("focus series=\(seriesID) delay=\(delay)")
        scheduleAttempt(seriesID: seriesID, delay: delay)
    }

    /// 手动重试当前卡片预览。
    func retry(seriesID: String) {
        log("manual retry series=\(seriesID)")
        focus(seriesID: seriesID, delay: 0)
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
        preloadTask?.cancel()
        preloadTask = nil
        preloadInFlight = nil
        log("pause series=\(currentSeriesID ?? "-")")
    }

    /// 回到首页/前台且当前卡片仍可见时恢复预览；未就绪则重新尝试。
    func resumeCurrent(seriesID: String) {
        isPaused = false
        configureAudioSession()
        if activeSeriesID == seriesID, isReady, player.currentItem != nil {
            shouldPlay = true
            player.isMuted = false
            player.volume = 1.0
            player.play()
            log("resume playing series=\(seriesID) muted=\(player.isMuted)")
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
        preloadTask?.cancel()
        preloadTask = nil
        preloadInFlight = nil
        generation += 1
        player.pause()
        player.replaceCurrentItem(with: nil)
        cleanupObservers()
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

    private func scheduleAttempt(seriesID: String, delay: Double) {
        focusTask?.cancel()
        generation += 1
        let gen = generation
        focusTask = Task { @MainActor [weak self] in
            if delay > 0 {
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            }
            guard !Task.isCancelled, let self else { return }
            guard self.generation == gen, self.currentSeriesID == seriesID, self.shouldPlay, !self.isPaused else { return }
            await self.load(seriesID: seriesID, generation: gen)
        }
    }

    private func pauseAndDetachItem() {
        log("detach item series=\(currentSeriesID ?? "-")")
        focusTask?.cancel()
        focusTask = nil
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
        if let failedToEndObserver {
            NotificationCenter.default.removeObserver(failedToEndObserver)
            self.failedToEndObserver = nil
        }
    }

    private func load(seriesID: String, generation gen: Int) async {
        guard gen == generation, currentSeriesID == seriesID, shouldPlay, !isPaused else { return }
        let startedAt = Date()
        log("load start series=\(seriesID) gen=\(gen)")
        startTimeout(seriesID: seriesID, generation: gen)

        do {
            // 与 PlayerHost 一致：不要求 Keychain token；Cookie 已在登录/启动时恢复，这里不再串行 await。
            let baseURL = APIClient.shared.baseURL
            let matchingCookies = (HTTPCookieStorage.shared.cookies(for: baseURL) ?? [])
                .filter { $0.name == KeychainStore.sessionCookieName }
            log("load auth series=\(seriesID) hg_session_for_base=\(matchingCookies.count)")

            let resp = try await episodesForPreview(seriesID: seriesID)
            guard !Task.isCancelled, gen == generation, currentSeriesID == seriesID, shouldPlay, !isPaused else { return }
            let playable = resp.episodes.filter { !$0.vid.isEmpty }
            log("load episodes series=\(seriesID) total=\(resp.episodes.count) playable=\(playable.count) elapsed=\(String(format: "%.2f", Date().timeIntervalSince(startedAt)))s")
            guard let episode = playable.first else {
                handleFailure(seriesID: seriesID, generation: gen, reason: "暂无可播剧集")
                return
            }
            guard let url = APIClient.shared.streamURL(vid: episode.vid) else {
                handleFailure(seriesID: seriesID, generation: gen, reason: "取流地址无效")
                return
            }
            let headers = assetHeaders(for: url)
            log("load stream series=\(seriesID) ep=\(episode.index) vid=\(episode.vid) scheme=\(url.scheme ?? "-") headerKeys=\(headers.keys.sorted().joined(separator: ","))")

            let asset = AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
            let item = AVPlayerItem(asset: asset)
            item.preferredForwardBufferDuration = 2.0
            configureAudioSession()

            statusObservation = item.observe(\.status, options: [.new]) { [weak self] observed, _ in
                let status = observed.status
                let errorText = observed.error?.localizedDescription ?? ""
                Task { @MainActor [weak self] in
                    self?.handleStatus(status, errorText: errorText, generation: gen)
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
            failedToEndObserver = NotificationCenter.default.addObserver(
                forName: .AVPlayerItemFailedToPlayToEndTime,
                object: item,
                queue: .main
            ) { [weak self] note in
                let err = (note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error)?.localizedDescription ?? "unknown"
                Task { @MainActor [weak self] in
                    self?.handleFailedToPlayToEnd(errorText: err, generation: gen)
                }
            }
            player.isMuted = false
            player.volume = 1.0
            player.replaceCurrentItem(with: item)
            log("load item replaced series=\(seriesID) initialStatus=\(item.status.rawValue) elapsed=\(String(format: "%.2f", Date().timeIntervalSince(startedAt)))s")
            if item.status == .readyToPlay {
                handleStatus(.readyToPlay, errorText: "", generation: gen)
            }
        } catch is CancellationError {
            log("load cancelled series=\(seriesID)")
            return
        } catch let error as APIError {
            guard gen == generation, currentSeriesID == seriesID else { return }
            log("load APIError series=\(seriesID) \(describeAPIError(error))")
            switch error {
            case .unauthorized:
                // APIClient 401 已触发 clearSession + SessionStore 自动登出；这里只记录并提示准确文案
                handleFailure(seriesID: seriesID, generation: gen, reason: "登录已过期")
            case .http(let status, let detail):
                handleFailure(seriesID: seriesID, generation: gen, reason: shortReason(status: status, detail: detail))
            case .network:
                handleFailure(seriesID: seriesID, generation: gen, reason: "网络异常")
            case .decoding:
                handleFailure(seriesID: seriesID, generation: gen, reason: "数据解析失败")
            case .invalidURL:
                handleFailure(seriesID: seriesID, generation: gen, reason: "地址无效")
            case .server:
                handleFailure(seriesID: seriesID, generation: gen, reason: "加载失败")
            }
        } catch {
            guard gen == generation, currentSeriesID == seriesID else { return }
            log("load failed series=\(seriesID) error=\(error.localizedDescription)")
            handleFailure(seriesID: seriesID, generation: gen, reason: shortReason(for: error))
        }
    }

    /// 预取下一张：只缓存 /episodes 并调用 /prewarm（不创建第二播放器、不 preroll），切卡时直接命中缓存。
    func preload(seriesID: String) {
        guard shouldPlay, !isPaused, !seriesID.isEmpty, seriesID != currentSeriesID else { return }
        let baseURL = APIClient.shared.baseURL
        let userID = SessionStore.shared.user?.id ?? ""
        if FeedEpisodeCache.shared.response(seriesID: seriesID, baseURL: baseURL, userID: userID) != nil { return }
        if preloadInFlight == seriesID { return }
        preloadInFlight = seriesID
        preloadTask?.cancel()
        log("preload start series=\(seriesID)")
        preloadTask = Task { @MainActor [weak self] in
            defer {
                if self?.preloadInFlight == seriesID { self?.preloadInFlight = nil }
            }
            do {
                let resp = try await APIClient.shared.fetchEpisodes(seriesID: seriesID)
                guard !Task.isCancelled else { return }
                FeedEpisodeCache.shared.store(resp, seriesID: seriesID, baseURL: baseURL, userID: userID)
                guard let ep = resp.episodes.first(where: { !$0.vid.isEmpty }) else { return }
                _ = try? await APIClient.shared.prewarm(vid: ep.vid, quality: "best")
                self?.log("preload warmed series=\(seriesID) ep=\(ep.index) vid=\(ep.vid)")
            } catch is CancellationError {
                self?.log("preload cancelled series=\(seriesID)")
            } catch {
                self?.log("preload failed series=\(seriesID) error=\(error.localizedDescription)")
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

    private func startTimeout(seriesID: String, generation gen: Int) {
        timeoutTask?.cancel()
        let timeout = loadTimeout
        timeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            guard self.generation == gen, self.currentSeriesID == seriesID, !self.isReady else { return }
            self.log("timeout series=\(seriesID) after \(timeout)s")
            self.handleFailure(seriesID: seriesID, generation: gen, reason: "加载超时")
        }
    }

    private func handleStatus(_ status: AVPlayerItem.Status, errorText: String, generation gen: Int) {
        guard gen == generation, currentSeriesID != nil else { return }
        log("item status=\(status.rawValue) series=\(currentSeriesID ?? "-") error=\(errorText)")
        switch status {
        case .readyToPlay:
            timeoutTask?.cancel()
            timeoutTask = nil
            guard shouldPlay, !isPaused else { return }
            configureAudioSession()
            isReady = true
            if let sid = currentSeriesID { activeSeriesID = sid }
            failureText = nil
            failedSeriesID = nil
            consecutiveFailures = 0
            player.isMuted = false
            player.volume = 1.0
            player.play()
            log("ready -> play series=\(currentSeriesID ?? "-") muted=\(player.isMuted) volume=\(player.volume)")
        case .failed:
            if let sid = currentSeriesID {
                let detail = describeItemError(player.currentItem)
                log("item failed detail series=\(sid) \(detail)")
                handleFailure(seriesID: sid, generation: gen, reason: itemFailureReason(player.currentItem))
            }
        case .unknown:
            break
        @unknown default:
            break
        }
    }

    private func handleFailedToPlayToEnd(errorText: String, generation gen: Int) {
        guard gen == generation, let sid = currentSeriesID else { return }
        let detail = describeItemError(player.currentItem)
        log("failedToPlayToEnd series=\(sid) error=\(errorText) \(detail)")
        handleFailure(seriesID: sid, generation: gen, reason: itemFailureReason(player.currentItem))
    }

    private func handleTimeControlStatus(_ status: AVPlayer.TimeControlStatus, waitingReason: String) {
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

    private func handleFailure(seriesID: String, generation gen: Int, reason: String) {
        guard gen == generation, currentSeriesID == seriesID else { return }
        log("failure series=\(seriesID) reason=\(reason) count=\(consecutiveFailures + 1) playerError=\(player.error?.localizedDescription ?? "-") item=\(describeItemError(player.currentItem))")
        pauseAndDetachItem()
        activeSeriesID = seriesID
        guard shouldPlay, !isPaused else { return }
        consecutiveFailures += 1
        failureText = reason
        failedSeriesID = seriesID
        let delay = retryDelay(for: consecutiveFailures)
        log("retry scheduled series=\(seriesID) delay=\(delay)s")
        scheduleAttempt(seriesID: seriesID, delay: delay)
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

    private func loopCurrent() {
        guard shouldPlay, isReady, player.currentItem != nil else { return }
        player.seek(to: .zero)
        player.play()
        log("loop series=\(currentSeriesID ?? "-")")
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

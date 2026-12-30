import AVFoundation
import SwiftUI
import UIKit

/// 首页信息流静音预览播放器：全首页最多 1 个 AVPlayer，仅当前可见卡片加载并播放首集。
/// - 静音 + `.ambient` 音频会话，不打断用户正在播放的音乐；
/// - 卡片切换先暂停并释放旧 item，再防抖 0.35s 拉取 /play 播放信息，快速滑动不频繁起播；
/// - 失败/无片源静默回退封面；离开首页或切到后台释放/暂停。
@MainActor
final class FeedPreviewCoordinator: ObservableObject {
    static let shared = FeedPreviewCoordinator()

    let player: AVPlayer
    @Published private(set) var activeSeriesID: String?
    @Published private(set) var isReady = false

    private var focusTask: Task<Void, Never>?
    private var statusObservation: NSKeyValueObservation?
    private var endObserver: NSObjectProtocol?
    private var generation = 0
    private var currentSeriesID: String?
    private var shouldPlay = false
    private var failedSeries: Set<String> = []
    private var isPaused = false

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
        generation += 1
        let gen = generation

        // 停止旧播放并释放旧 item（切走立即暂停/释放）
        pauseAndDetachItem()

        currentSeriesID = seriesID
        activeSeriesID = seriesID
        shouldPlay = true
        isPaused = false

        guard !failedSeries.contains(seriesID) else {
            activeSeriesID = nil
            shouldPlay = false
            return
        }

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
        player.pause()
    }

    /// 回到首页且当前卡片仍可见时恢复预览。
    func resumeCurrent(seriesID: String) {
        isPaused = false
        configureAmbientSession()
        if activeSeriesID == seriesID, isReady, player.currentItem != nil {
            shouldPlay = true
            player.play()
        } else {
            focus(seriesID: seriesID, delay: 0.15)
        }
    }

    /// 离开首页或切换分类时彻底释放播放器与 item。
    func stop(clearHistory: Bool = true) {
        focusTask?.cancel()
        focusTask = nil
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
            failedSeries.removeAll()
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    private func pauseAndDetachItem() {
        focusTask?.cancel()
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
        do {
            let info = try await APIClient.shared.fetchPlayInfo(seriesID: seriesID, episodeIndex: nil, quality: "best")
            guard !Task.isCancelled, generation == gen, currentSeriesID == seriesID, shouldPlay else { return }
            guard let url = info.streamURL, url.scheme?.lowercased() == "https" else {
                markFailed(seriesID)
                return
            }
            let headers = APIClient.shared.streamHeaders(for: url)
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
            if item.status == .readyToPlay {
                handleStatus(.readyToPlay, generation: gen)
            }
        } catch is CancellationError {
            return
        } catch {
            guard generation == gen, currentSeriesID == seriesID else { return }
            markFailed(seriesID)
        }
    }

    private func handleStatus(_ status: AVPlayerItem.Status, generation gen: Int) {
        guard gen == generation, currentSeriesID != nil else { return }
        switch status {
        case .readyToPlay:
            guard shouldPlay, !isPaused else { return }
            configureAmbientSession()
            isReady = true
            player.isMuted = true
            player.play()
        case .failed:
            if let sid = currentSeriesID { markFailed(sid) }
        case .unknown:
            break
        @unknown default:
            break
        }
    }

    private func loopCurrent() {
        guard shouldPlay, isReady, player.currentItem != nil else { return }
        player.seek(to: .zero)
        player.play()
    }

    private func markFailed(_ seriesID: String) {
        failedSeries.insert(seriesID)
        player.pause()
        player.replaceCurrentItem(with: nil)
        cleanupObservers()
        isReady = false
        if currentSeriesID == seriesID { activeSeriesID = nil }
        shouldPlay = false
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

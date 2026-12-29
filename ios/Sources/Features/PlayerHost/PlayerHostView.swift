import SwiftUI

struct PlayerRequest: Identifiable, Equatable {
    let id = UUID()
    let seriesID: String
    let title: String
    var cover: String = ""
    var copyright: String = ""
    var startEpisode: Int? = nil
}

struct PlayerHostView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(UserLibraryStore.self) private var library
    let request: PlayerRequest

    private enum LoadState {
        case loading
        case loaded(items: [PlaybackItem], startIndex: Int, episodeNumbers: [Int], title: String, cover: String, copyright: String)
        case failed(String)
    }

    @State private var state: LoadState = .loading

    var body: some View {
        ZStack {
            Color.hgPlayerBg.ignoresSafeArea()
            switch state {
            case .loading:
                VStack(spacing: 14) {
                    ProgressView().tint(Color.hgBrand).scaleEffect(1.15)
                    Text("正在加载《\(request.title)》…")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.8))
                }
            case .failed(let message):
                VStack(spacing: 16) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 34, weight: .semibold))
                        .foregroundStyle(Color.hgBrand)
                    Text("无法播放").font(.system(size: 19, weight: .heavy)).foregroundStyle(.white)
                    Text(message)
                        .font(.system(size: 13.5))
                        .foregroundStyle(.white.opacity(0.72))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 30)
                    HStack(spacing: 12) {
                        Button("返回") { dismiss() }
                            .buttonStyle(.plain)
                            .foregroundStyle(.white)
                            .padding(.horizontal, 24).padding(.vertical, 11)
                            .background(Color.white.opacity(0.14), in: Capsule())
                        Button("重试") { Task { await load(force: true) } }
                            .buttonStyle(.plain)
                            .foregroundStyle(.white)
                            .padding(.horizontal, 24).padding(.vertical, 11)
                            .background(Color.hgBrandGradient, in: Capsule())
                    }
                }
            case .loaded(let items, let startIndex, let epNumbers, let title, let cover, let copyright):
                PlayerScreen(
                    items: items,
                    startIndex: startIndex,
                    onClose: { dismiss() },
                    onEpisodeChange: { idx in
                        guard epNumbers.indices.contains(idx) else { return }
                        let ep = epNumbers[idx]
                        library.touchHistory(sid: request.seriesID, title: title, cover: cover, ep: ep, total: epNumbers.count, copyright: copyright)
                    }
                )
                .ignoresSafeArea()
            }
        }
        .preferredColorScheme(.dark)
        .task { await load(force: false) }
    }

    private func load(force: Bool) async {
        if !force, case .loaded = state { return }
        state = .loading
        do {
            let resp = try await APIClient.shared.fetchEpisodes(seriesID: request.seriesID)
            let playable = resp.episodes.filter { !$0.vid.isEmpty }
            guard !playable.isEmpty else {
                state = .failed("该剧暂无可播放剧集")
                return
            }
            var items: [PlaybackItem] = []
            var epNumbers: [Int] = []
            for ep in playable {
                guard let url = APIClient.shared.streamURL(vid: ep.vid) else { continue }
                let headers = APIClient.shared.streamHeaders(for: url)
                items.append(PlaybackItem(
                    id: "\(request.seriesID)-\(ep.index)-\(ep.vid)",
                    title: resp.meta.title.isEmpty ? request.title : resp.meta.title,
                    subtitle: "第 \(ep.index) 集",
                    streamURL: url,
                    headers: headers
                ))
                epNumbers.append(ep.index)
            }
            guard !items.isEmpty else {
                state = .failed("暂时无法生成播放地址")
                return
            }
            let wanted = request.startEpisode ?? library.lastEpisode(for: request.seriesID) ?? epNumbers[0]
            let startIndex = epNumbers.firstIndex(of: wanted) ?? 0
            let title = resp.meta.title.isEmpty ? request.title : resp.meta.title
            let cover = resp.meta.cover.isEmpty ? request.cover : resp.meta.cover
            let copyright = request.copyright.isEmpty ? resp.meta.copyright : request.copyright
            library.touchHistory(sid: request.seriesID, title: title, cover: cover, ep: epNumbers[startIndex], total: epNumbers.count, copyright: copyright)
            state = .loaded(items: items, startIndex: startIndex, episodeNumbers: epNumbers, title: title, cover: cover, copyright: copyright)
        } catch is CancellationError {
            return
        } catch {
            state = .failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        }
    }
}

import SwiftUI
import UIKit

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

struct DramaDetailSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(SessionStore.self) private var session
    @Environment(UserLibraryStore.self) private var library
    @Environment(DownloadTasksStore.self) private var downloads
    let drama: HGDrama
    var onPlay: (PlayerRequest) -> Void
    @State private var detail: HGDramaDetail?
    @State private var episodes: [HGEpisode] = []
    @State private var loading = true
    @State private var toastText: String?
    @State private var embyTracked = false
    @State private var embyBusy = false
    @State private var downloadBusy = false

    private var sid: String { drama.seriesID }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(alignment: .top, spacing: 14) {
                        HGCover(urlString: detail?.cover.isEmpty == false ? detail?.cover : drama.cover)
                            .frame(width: 104, height: 138)
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .shadow(color: Color(hex: 0x9A4632).opacity(0.18), radius: 10, x: 0, y: 5)
                        VStack(alignment: .leading, spacing: 8) {
                            Text((detail?.title.isEmpty == false ? detail?.title : drama.title) ?? drama.title)
                                .font(.system(size: 20, weight: .heavy, design: .rounded))
                                .foregroundStyle(Color.hgText)
                            HStack(spacing: 6) {
                                if drama.episodeCount > 0 { HGPill(text: "\(drama.episodeCount) 集", highlighted: true) }
                                if let status = detail?.status, !status.isEmpty { HGPill(text: status) }
                                if !drama.copyright.isEmpty { HGPill(text: drama.copyright) }
                            }
                            HStack(spacing: 8) {
                                Button {
                                    Haptics.impact(.light)
                                    let fav = library.toggleFavorite(sid: sid, title: drama.title, cover: drama.cover, ep: 1, total: drama.episodeCount, copyright: drama.copyright)
                                    toastText = fav ? "已加入追剧" : "已取消追剧"
                                } label: {
                                    Label(library.isFavorite(sid) ? "已追剧" : "追剧", systemImage: library.isFavorite(sid) ? "star.fill" : "star")
                                        .font(.system(size: 13.5, weight: .bold))
                                        .foregroundStyle(library.isFavorite(sid) ? Color.white : Color.hgBrand)
                                        .padding(.horizontal, 14).padding(.vertical, 9)
                                        .background(library.isFavorite(sid) ? AnyShapeStyle(Color.hgBrand) : AnyShapeStyle(Color.hgSurface), in: Capsule())
                                        .overlay(Capsule().strokeBorder(Color.hgBrand.opacity(library.isFavorite(sid) ? 0 : 0.35), lineWidth: 1))
                                }
                                .buttonStyle(PressableButtonStyle(scale: 0.94))
                            }
                        }
                    }

                    if let tags = detail?.tags, !tags.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 7) {
                                ForEach(tags, id: \.self) { HGPill(text: $0) }
                            }
                        }
                    }

                    let desc = (detail?.abstract.isEmpty == false ? detail?.abstract : drama.abstract) ?? ""
                    if !desc.isEmpty {
                        Text(desc)
                            .font(.system(size: 13.5))
                            .foregroundStyle(Color.hgTextDim)
                            .lineSpacing(4)
                    }

                    HGPrimaryButton(title: "立即观看", systemImage: "play.fill") {
                        dismiss()
                        onPlay(PlayerRequest(seriesID: sid, title: drama.title, cover: drama.cover, copyright: drama.copyright))
                    }

                    HStack(spacing: 10) {
                        Button {
                            Task { await startDownload() }
                        } label: {
                            Label(downloadBusy ? "提交中…" : "下载本剧", systemImage: "arrow.down.to.line")
                                .font(.system(size: 13.5, weight: .bold))
                                .foregroundStyle(Color.hgTextDim)
                                .frame(maxWidth: .infinity).frame(height: 42)
                                .background(Color.hgSurface, in: Capsule())
                                .overlay(Capsule().strokeBorder(Color.hgLine, lineWidth: 1))
                        }
                        .buttonStyle(PressableButtonStyle(scale: 0.97))
                        .disabled(downloadBusy)

                        if session.isAdmin {
                            Button {
                                Task { await toggleEmby() }
                            } label: {
                                Label(embyTracked ? "已入库" : (embyBusy ? "入库中…" : "加入 Emby"), systemImage: embyTracked ? "checkmark.circle.fill" : "tv")
                                    .font(.system(size: 13.5, weight: .bold))
                                    .foregroundStyle(embyTracked ? Color.white : Color.hgBrand)
                                    .frame(maxWidth: .infinity).frame(height: 42)
                                    .background(embyTracked ? AnyShapeStyle(Color.hgBrand) : AnyShapeStyle(Color(hex: 0xFFF0EB)), in: Capsule())
                            }
                            .buttonStyle(PressableButtonStyle(scale: 0.97))
                            .disabled(embyBusy)
                        }
                    }

                    if !episodes.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            HGSectionHeader(title: "选集", subtitle: "共 \(episodes.count) 集")
                            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 5), spacing: 8) {
                                ForEach(episodes) { ep in
                                    Button {
                                        dismiss()
                                        onPlay(PlayerRequest(seriesID: sid, title: drama.title, cover: drama.cover, copyright: drama.copyright, startEpisode: ep.index))
                                    } label: {
                                        Text("\(ep.index)")
                                            .font(.system(size: 13.5, weight: .semibold))
                                            .foregroundStyle(Color.hgText)
                                            .frame(maxWidth: .infinity).frame(height: 40)
                                            .background(library.lastEpisode(for: sid) == ep.index ? Color(hex: 0xFFF0EB) : Color.hgSurface, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                                            .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(library.lastEpisode(for: sid) == ep.index ? Color.hgBrand.opacity(0.4) : Color.hgLine, lineWidth: 1))
                                    }
                                    .buttonStyle(PressableButtonStyle(scale: 0.94))
                                }
                            }
                        }
                    } else if loading {
                        ProgressView().tint(Color.hgBrand).frame(maxWidth: .infinity).padding(.vertical, 16)
                    }
                }
                .padding(18)
            }
            .background(Color.hgBg.ignoresSafeArea())
            .navigationTitle("短剧详情")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark").font(.system(size: 13, weight: .bold)).foregroundStyle(Color.hgTextDim)
                            .frame(width: 30, height: 30).background(Color.hgSurfaceSoft, in: Circle())
                    }
                }
            }
            .overlay(alignment: .bottom) {
                if let toastText, !toastText.isEmpty {
                    HGToastView(text: toastText).padding(.bottom, 26).transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.easeInOut(duration: 0.2), value: toastText)
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .task { await load() }
    }

    private func load() async {
        loading = true
        do {
            let resp = try await APIClient.shared.fetchEpisodes(seriesID: sid)
            detail = resp.meta
            episodes = resp.episodes
        } catch {
            // 详情加载失败时仍可播放（播放器会重新拉取）
        }
        if session.isAdmin {
            if let st = try? await APIClient.shared.fetchEmbyStatus(seriesID: sid) {
                embyTracked = st.series?.tracked ?? false
            }
        }
        loading = false
    }

    private func toggleEmby() async {
        guard !embyBusy else { return }
        if embyTracked {
            showToast("已在 Emby 媒体库中，如需重新同步请到 Emby 管理")
            return
        }
        embyBusy = true
        do {
            let r = try await APIClient.shared.embyAdd(seriesID: sid, title: drama.title)
            if r.skipped == true {
                embyTracked = true
                showToast(r.message ?? "已全部在 Emby 媒体库中")
            } else {
                showToast("已提交入库任务，后台正在加入整部剧…")
            }
        } catch {
            showToast("加入 Emby 失败：" + ((error as? LocalizedError)?.errorDescription ?? error.localizedDescription))
        }
        embyBusy = false
    }

    private func startDownload() async {
        guard !downloadBusy else { return }
        downloadBusy = true
        do {
            let task = try await APIClient.shared.createDownload(seriesID: sid, start: nil, end: nil)
            downloads.add(id: task.id, seriesId: sid, title: task.title.isEmpty ? drama.title : task.title, start: nil, end: nil)
            showToast("已创建下载任务，可在「我的 → 下载任务」查看进度")
        } catch {
            showToast("下载失败：" + ((error as? LocalizedError)?.errorDescription ?? error.localizedDescription))
        }
        downloadBusy = false
    }

    private func showToast(_ text: String) {
        toastText = text
        Task {
            try? await Task.sleep(nanoseconds: 2_400_000_000)
            if toastText == text { toastText = nil }
        }
    }
}

struct HomeFeedView: View {
    @Environment(SessionStore.self) private var session
    @Environment(UserLibraryStore.self) private var library
    @State private var items: [HGDrama] = []
    @State private var loading = true
    @State private var errorMessage: String?
    @State private var currentID: String?
    @State private var playerRequest: PlayerRequest?
    @State private var detailDrama: HGDrama?
    @State private var shareDrama: HGDrama?
    @State private var showSearch = false
    @State private var toastText: String?
    @State private var embyBusyID: String?

    var body: some View {
        VStack(spacing: 0) {
            header
            GeometryReader { geo in
                ZStack {
                    Color.hgPlayerBg
                    if loading {
                        feedLoading
                    } else if let errorMessage {
                        VStack {
                            Spacer()
                            HGErrorBanner(message: errorMessage, retry: { Task { await load(force: true) } })
                            Spacer()
                        }
                    } else if items.isEmpty {
                        VStack {
                            Spacer()
                            HGEmptyState(icon: "film", title: "暂无推荐内容", subtitle: "稍后重试")
                            Spacer()
                        }
                    } else {
                        ScrollView(.vertical, showsIndicators: false) {
                            LazyVStack(spacing: 0) {
                                ForEach(items) { drama in
                                    let idx = items.firstIndex(where: { $0.id == drama.id }) ?? 0
                                    FeedCardView(
                                        drama: drama,
                                        index: idx,
                                        total: items.count,
                                        isFavorite: library.isFavorite(drama.seriesID),
                                        seenEpisode: library.lastEpisode(for: drama.seriesID),
                                        isAdmin: session.isAdmin,
                                        embyBusy: embyBusyID == drama.seriesID,
                                        onPlay: { openPlayer(drama, startEpisode: nil) },
                                        onDetail: { detailDrama = drama },
                                        onFavorite: { toggleFavorite(drama) },
                                        onShare: { shareDrama = drama },
                                        onEmby: { Task { await addEmby(drama) } }
                                    )
                                    .frame(width: geo.size.width, height: geo.size.height)
                                    .id(drama.id)
                                }
                            }
                            .scrollTargetLayout()
                        }
                        .scrollTargetBehavior(.paging)
                        .scrollPosition(id: $currentID)
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 0))
        }
        .background(Color.hgBg.ignoresSafeArea())
        .task { if items.isEmpty { await load(force: false) } }
        .sheet(isPresented: $showSearch) {
            SearchSheetView()
        }
        .sheet(item: $detailDrama) { drama in
            DramaDetailSheet(drama: drama) { req in playerRequest = req }
        }
        .sheet(item: $shareDrama) { drama in
            ShareSheet(items: [shareText(for: drama)])
        }
        .fullScreenCover(item: $playerRequest) { req in
            PlayerHostView(request: req)
        }
        .overlay(alignment: .bottom) {
            if let toastText {
                HGToastView(text: toastText).padding(.bottom, 24).transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: toastText)
    }

    private var header: some View {
        HStack(spacing: 10) {
            BrandMark(size: 28)
            BrandTitle(size: 19)
            Spacer()
            Button {
                Haptics.impact(.light, intensity: 0.4)
                showSearch = true
            } label: {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Color.hgText)
                    .frame(width: 38, height: 38)
                    .background(Color.hgSurfaceSoft, in: Circle())
            }
            .buttonStyle(PressableButtonStyle(scale: 0.92))
            .accessibilityLabel("搜索")
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
        .padding(.bottom, 10)
    }

    private var feedLoading: some View {
        VStack(spacing: 12) {
            ProgressView().tint(Color.hgBrand)
            Text("正在加载推荐…")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.white.opacity(0.7))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func load(force: Bool) async {
        loading = true
        errorMessage = nil
        do {
            let page = try await APIClient.shared.fetchRank(board: .recommend, limit: 30)
            items = page.items
            if currentID == nil { currentID = items.first?.id }
        } catch is CancellationError {
            return
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
        loading = false
    }

    private func shareText(for drama: HGDrama) -> String {
        "《\(drama.title)》 果壳剧场 \(HGURL.defaultBaseURL.absoluteString)/"
    }

    private func openPlayer(_ drama: HGDrama, startEpisode: Int?) {
        Haptics.impact(.light, intensity: 0.5)
        playerRequest = PlayerRequest(seriesID: drama.seriesID, title: drama.title, cover: drama.cover, copyright: drama.copyright, startEpisode: startEpisode)
    }

    private func toggleFavorite(_ drama: HGDrama) {
        Haptics.impact(.light, intensity: 0.6)
        let fav = library.toggleFavorite(sid: drama.seriesID, title: drama.title, cover: drama.cover, ep: library.lastEpisode(for: drama.seriesID) ?? 1, total: drama.episodeCount, copyright: drama.copyright)
        showToast(fav ? "已加入追剧" : "已取消追剧")
    }

    private func addEmby(_ drama: HGDrama) async {
        guard session.isAdmin, embyBusyID == nil else { return }
        embyBusyID = drama.seriesID
        do {
            let r = try await APIClient.shared.embyAdd(seriesID: drama.seriesID, title: drama.title)
            showToast(r.skipped == true ? (r.message ?? "已全部在 Emby 媒体库中") : "已提交入库任务，后台正在加入整部剧…")
            Haptics.notify(.success)
        } catch {
            showToast("加入 Emby 失败：" + ((error as? LocalizedError)?.errorDescription ?? error.localizedDescription))
            Haptics.notify(.error)
        }
        embyBusyID = nil
    }

    private func showToast(_ text: String) {
        toastText = text
        Task {
            try? await Task.sleep(nanoseconds: 2_200_000_000)
            if toastText == text { toastText = nil }
        }
    }
}

private struct FeedCardView: View {
    let drama: HGDrama
    let index: Int
    let total: Int
    let isFavorite: Bool
    let seenEpisode: Int?
    let isAdmin: Bool
    let embyBusy: Bool
    let onPlay: () -> Void
    let onDetail: () -> Void
    let onFavorite: () -> Void
    let onShare: () -> Void
    let onEmby: () -> Void

    var body: some View {
        GeometryReader { geo in
            ZStack {
                HGCover(urlString: bestCover)
                    .frame(width: geo.size.width, height: geo.size.height)
                    .clipped()

                LinearGradient(
                    stops: [
                        .init(color: .black.opacity(0.28), location: 0.0),
                        .init(color: .clear, location: 0.22),
                        .init(color: .clear, location: 0.48),
                        .init(color: .black.opacity(0.55), location: 0.72),
                        .init(color: .black.opacity(0.92), location: 1.0)
                    ],
                    startPoint: .top, endPoint: .bottom
                )
                .allowsHitTesting(false)

                VStack(spacing: 0) {
                    HStack {
                        HStack(spacing: 5) {
                            Circle().fill(Color.hgBrand).frame(width: 6, height: 6)
                            Text("正在热播").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.white.opacity(0.94))
                        }
                        .padding(.horizontal, 10).frame(height: 26)
                        .background(Color.black.opacity(0.38), in: Capsule())
                        Spacer()
                        Text("\(index + 1) / \(total)")
                            .font(.system(size: 11, weight: .semibold).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.9))
                            .padding(.horizontal, 9).frame(height: 24)
                            .background(Color.black.opacity(0.34), in: Capsule())
                    }
                    .padding(.horizontal, 14)
                    .padding(.top, 12)

                    Spacer(minLength: 12)

                    HStack(alignment: .bottom, spacing: 10) {
                        VStack(alignment: .leading, spacing: 7) {
                            Text(drama.title)
                                .font(.system(size: 22, weight: .heavy, design: .rounded))
                                .foregroundStyle(.white)
                                .lineLimit(2)
                                .shadow(color: .black.opacity(0.5), radius: 6, x: 0, y: 2)

                            HStack(spacing: 5) {
                                if let tag = drama.tags.first, !tag.isEmpty { HGPill(text: tag, dark: true) }
                                if drama.episodeCount > 0 { HGPill(text: "\(drama.episodeCount)集", dark: true) }
                                if let ep = seenEpisode, ep > 1 { HGPill(text: "看到第 \(ep) 集", dark: true) }
                            }

                            if !drama.abstract.isEmpty {
                                Text(drama.abstract)
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(.white.opacity(0.82))
                                    .lineLimit(2)
                                    .lineSpacing(2)
                                    .fixedSize(horizontal: false, vertical: true)
                            }

                            Button(action: onPlay) {
                                HStack(spacing: 6) {
                                    Image(systemName: "play.fill").font(.system(size: 12, weight: .bold))
                                    Text("立即观看").font(.system(size: 14, weight: .bold))
                                }
                                .foregroundStyle(.white)
                                .padding(.horizontal, 18).frame(height: 38)
                                .background(Color.hgBrand, in: Capsule())
                                .shadow(color: .black.opacity(0.25), radius: 8, x: 0, y: 4)
                            }
                            .buttonStyle(PressableButtonStyle(scale: 0.95))
                            .padding(.top, 2)
                        }
                        Spacer(minLength: 6)

                        VStack(spacing: 10) {
                            FeedRailButton(icon: isFavorite ? "star.fill" : "star", label: "追剧", active: isFavorite, action: onFavorite)
                            FeedRailButton(icon: "list.bullet", label: "选集", action: onPlay)
                            FeedRailButton(icon: "info.circle", label: "详情", action: onDetail)
                            FeedRailButton(icon: "square.and.arrow.up", label: "分享", action: onShare)
                            if isAdmin {
                                FeedRailButton(icon: embyBusy ? "hourglass" : "tv", label: "入库", action: onEmby)
                            }
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.bottom, 16)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { onPlay() }
        }
    }

    private var bestCover: String? {
        if !drama.horizCover.isEmpty { return drama.horizCover }
        return drama.cover.isEmpty ? nil : drama.cover
    }
}

private struct FeedRailButton: View {
    let icon: String
    let label: String
    var active: Bool = false
    let action: () -> Void
    var body: some View {
        Button {
            Haptics.impact(.light, intensity: 0.45)
            action()
        } label: {
            Image(systemName: icon)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 38, height: 38)
                .background(.ultraThinMaterial, in: Circle())
                .overlay(Circle().strokeBorder(.white.opacity(0.18), lineWidth: 0.8))
                .overlay(alignment: .topTrailing) {
                    if active {
                        Circle().fill(Color.hgBrand).frame(width: 8, height: 8).offset(x: 1, y: -1)
                    }
                }
        }
        .buttonStyle(PressableButtonStyle(scale: 0.9))
        .accessibilityLabel(label)
    }
}

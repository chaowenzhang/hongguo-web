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
                                        .background(library.isFavorite(sid) ? AnyShapeStyle(Color.hgBrandGradient) : AnyShapeStyle(Color.hgSurface), in: Capsule())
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
                                    .background(embyTracked ? AnyShapeStyle(Color.hgBrandGradient) : AnyShapeStyle(Color(hex: 0xFFF0EB)), in: Capsule())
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
        GeometryReader { geo in
            ZStack(alignment: .top) {
                Color.hgPlayerBg.ignoresSafeArea()
                if loading {
                    feedSkeleton
                } else if let errorMessage {
                    VStack {
                        Spacer()
                        HGErrorBanner(message: errorMessage) { Task { await load(force: true) } }
                        Spacer()
                    }
                } else if items.isEmpty {
                    VStack {
                        Spacer()
                        HGEmptyState(icon: "film", title: "暂无推荐内容", subtitle: "下拉或点击重试")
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
                                    onSelectEpisode: { ep in openPlayer(drama, startEpisode: ep) },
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
                    .ignoresSafeArea()
                }

                topBar
            }
        }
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
                HGToastView(text: toastText).padding(.bottom, 96).transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: toastText)
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 7) {
                BrandMark(size: 28)
                Text("果壳剧场")
                    .font(.system(size: 17, weight: .heavy, design: .rounded))
                    .foregroundStyle(.white)
            }
            .padding(.horizontal, 11)
            .frame(height: 38)
            .hgGlassCapsule(interactive: false)
            Spacer()
            Button {
                Haptics.impact(.light, intensity: 0.5)
                showSearch = true
            } label: {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 38, height: 38)
                    .hgGlassCapsule(interactive: true)
            }
            .buttonStyle(PressableButtonStyle(scale: 0.92))
            .accessibilityLabel("搜索")
        }
        .padding(.horizontal, 14)
        .padding(.top, 6)
    }

    private var feedSkeleton: some View {
        VStack(spacing: 12) {
            Spacer()
            ShimmerBlock(cornerRadius: 20).frame(height: 120).opacity(0.25).padding(.horizontal, 20)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.hgPlayerBg.ignoresSafeArea())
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
    let onSelectEpisode: (Int) -> Void
    let onDetail: () -> Void
    let onFavorite: () -> Void
    let onShare: () -> Void
    let onEmby: () -> Void

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .bottom) {
                HGCover(urlString: bestCover)
                    .frame(width: geo.size.width, height: geo.size.height)
                    .clipped()

                LinearGradient(colors: [.black.opacity(0.42), .clear, .clear, .black.opacity(0.86)], startPoint: .top, endPoint: .bottom)
                    .allowsHitTesting(false)

                VStack(alignment: .leading, spacing: 0) {
                    HStack {
                        HStack(spacing: 6) {
                            Circle().fill(Color.hgBrand).frame(width: 6, height: 6)
                            Text("正在热播").font(.system(size: 11.5, weight: .bold)).foregroundStyle(.white.opacity(0.92))
                        }
                        .padding(.horizontal, 11).frame(height: 28)
                        .background(Color.black.opacity(0.34), in: Capsule())
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 0.8))
                        Spacer()
                        Text("\(index + 1) / \(total)")
                            .font(.system(size: 11, weight: .semibold).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.85))
                            .padding(.horizontal, 9).frame(height: 26)
                            .background(Color.black.opacity(0.3), in: Capsule())
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 62)

                    Spacer()

                    HStack(alignment: .bottom, spacing: 8) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(drama.title)
                                .font(.system(size: 23, weight: .heavy, design: .rounded))
                                .foregroundStyle(.white)
                                .lineLimit(2)
                                .shadow(color: .black.opacity(0.45), radius: 8, x: 0, y: 2)
                            HStack(spacing: 6) {
                                if let tag = drama.tags.first, !tag.isEmpty { HGPill(text: tag, highlighted: true, dark: true) }
                                if drama.episodeCount > 0 { HGPill(text: "\(drama.episodeCount)集", dark: true) }
                                if let ep = seenEpisode, ep > 1 { HGPill(text: "看到第 \(ep) 集", dark: true) }
                            }
                            if !drama.abstract.isEmpty {
                                Text(drama.abstract)
                                    .font(.system(size: 12.8))
                                    .foregroundStyle(.white.opacity(0.84))
                                    .lineLimit(2)
                                    .lineSpacing(2)
                            }
                            Button(action: onPlay) {
                                HStack(spacing: 7) {
                                    Image(systemName: "play.fill").font(.system(size: 13, weight: .bold))
                                    Text("立即观看").font(.system(size: 14.5, weight: .heavy))
                                }
                                .foregroundStyle(.white)
                                .padding(.horizontal, 20).frame(height: 42)
                                .background(Color.hgBrandGradient, in: Capsule())
                                .shadow(color: Color.hgBrand.opacity(0.4), radius: 12, x: 0, y: 7)
                            }
                            .buttonStyle(PressableButtonStyle(scale: 0.95))
                            .padding(.top, 2)
                        }
                        Spacer(minLength: 58)

                        VStack(spacing: 14) {
                            FeedRailButton(icon: isFavorite ? "star.fill" : "star", label: "追剧", active: isFavorite, action: onFavorite)
                            FeedRailButton(icon: "list.bullet.rectangle", label: "选集", action: onPlay)
                            FeedRailButton(icon: "info.circle", label: "详情", action: onDetail)
                            FeedRailButton(icon: "square.and.arrow.up", label: "分享", action: onShare)
                            if isAdmin {
                                FeedRailButton(icon: embyBusy ? "hourglass" : "tv", label: "入库", action: onEmby)
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 104)

                    if index == 0 {
                        HStack(spacing: 4) {
                            Text("上滑切换下一部").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.white.opacity(0.6))
                            Image(systemName: "chevron.up").font(.system(size: 9, weight: .bold)).foregroundStyle(.white.opacity(0.6))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.bottom, 86)
                    } else {
                        Spacer().frame(height: 86)
                    }
                }
            }
            .contentShape(Rectangle())
            .onTapGesture {
                if geo.size.height > 0 { onPlay() }
            }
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
            Haptics.impact(.light, intensity: 0.55)
            action()
        } label: {
            VStack(spacing: 4) {
                ZStack {
                    Circle()
                        .fill(active ? AnyShapeStyle(Color.hgBrandGradient) : AnyShapeStyle(Color.black.opacity(0.34)))
                        .frame(width: 44, height: 44)
                    Circle().strokeBorder(Color.white.opacity(active ? 0 : 0.18), lineWidth: 1).frame(width: 44, height: 44)
                    Image(systemName: icon)
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(active ? Color.white : Color.white)
                }
                Text(label).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.white.opacity(0.9))
                    .shadow(color: .black.opacity(0.5), radius: 3)
            }
        }
        .buttonStyle(PressableButtonStyle(scale: 0.9))
        .accessibilityLabel(label)
    }
}

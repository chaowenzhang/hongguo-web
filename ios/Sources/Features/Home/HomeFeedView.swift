import AVFoundation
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
        .preferredColorScheme(.light)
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

enum HomeCategory: Identifiable, Equatable {
    case recommend
    case genre(HGGenre)

    static let all: [HomeCategory] = [.recommend] + HGGenre.allCases.map { .genre($0) }

    var id: String {
        switch self {
        case .recommend: return "recommend"
        case .genre(let g): return "genre-\(g.rawValue)"
        }
    }

    var title: String {
        switch self {
        case .recommend: return "推荐"
        case .genre(let g): return g.displayName
        }
    }
}

struct HomeFeedView: View {
    let isActive: Bool
    @Environment(SessionStore.self) private var session
    @Environment(UserLibraryStore.self) private var library
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var preview = FeedPreviewCoordinator.shared
    @Namespace private var categoryNS

    @State private var selectedCategory: HomeCategory = .recommend
    @State private var refreshToken = 0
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
    @State private var loadGeneration = 0

    var body: some View {
        VStack(spacing: 0) {
            categoryBar
            feedArea
                .padding(.top, 6)
        }
        .background(Color.hgPlayerBg.ignoresSafeArea())
        .task(id: "\(selectedCategory.id)-\(refreshToken)") {
            await loadCategory(selectedCategory)
        }
        .onChange(of: currentID) { _, _ in
            schedulePreviewForCurrent()
        }
        .onChange(of: isActive) { _, active in
            if active {
                schedulePreviewForCurrent()
            } else {
                preview.stop(clearHistory: true)
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                if isActive, playerRequest == nil { resumePreview() }
            } else {
                preview.pause()
            }
        }
        .onChange(of: playerRequest) { _, req in
            if req != nil {
                preview.pause()
            } else {
                resumePreview()
            }
        }
        .onAppear {
            if isActive, playerRequest == nil { schedulePreviewForCurrent() }
        }
        .onDisappear {
            if playerRequest == nil { preview.stop(clearHistory: true) }
        }
        .onChange(of: showSearch) { _, open in
            handleOverlayChange(open)
        }
        .onChange(of: detailDrama) { _, item in
            handleOverlayChange(item != nil)
        }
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

    // MARK: - 顶部轻量分类栏（与状态栏同材质延伸，去掉独立黑色大胶囊）

    private var categoryBar: some View {
        HStack(spacing: 2) {
            Menu {
                Button {
                    Haptics.selection()
                    refreshToken += 1
                } label: { Label("刷新当前分类", systemImage: "arrow.clockwise") }
                Button {
                    showSearch = true
                } label: { Label("搜索短剧", systemImage: "magnifyingglass") }
            } label: {
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.92))
                    .frame(width: 42, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("更多")

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 24) {
                    ForEach(HomeCategory.all) { cat in
                        let selected = cat == selectedCategory
                        Button {
                            selectCategory(cat)
                        } label: {
                            VStack(spacing: 4) {
                                Text(cat.title)
                                    .font(.system(size: 15.5, weight: selected ? .bold : .medium))
                                    .foregroundStyle(selected ? Color.white : Color.white.opacity(0.55))
                                ZStack {
                                    Color.clear.frame(width: 22, height: 3)
                                    if selected {
                                        Capsule()
                                            .fill(Color.white)
                                            .frame(width: 22, height: 3)
                                            .matchedGeometryEffect(id: "homeCategoryIndicator", in: categoryNS)
                                    }
                                }
                            }
                            .padding(.vertical, 4)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(cat.title)
                        .accessibilityAddTraits(selected ? [.isSelected] : [])
                    }
                }
                .padding(.horizontal, 4)
            }

            Button {
                Haptics.impact(.light, intensity: 0.4)
                showSearch = true
            } label: {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.92))
                    .frame(width: 42, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("搜索")
        }
        .frame(height: 44)
        .padding(.horizontal, 6)
        .background {
            ZStack {
                Rectangle().fill(.ultraThinMaterial)
                Color.hgPlayerBg.opacity(0.62)
            }
            .ignoresSafeArea(edges: .top)
        }
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(Color.white.opacity(0.08))
                .frame(height: 0.5)
        }
    }

    // MARK: - 竖滑 Feed（严格按可用高度分页，避免下一张卡片从 Dock 下透出）

    private var feedArea: some View {
        GeometryReader { geo in
            ZStack {
                Color.hgPlayerBg
                if loading {
                    FeedSkeletonView()
                        .transition(.opacity)
                } else if let errorMessage {
                    VStack {
                        Spacer()
                        HGErrorBanner(message: errorMessage, retry: { Task { await loadCategory(selectedCategory) } })
                        Spacer()
                    }
                    .transition(.opacity)
                } else if items.isEmpty {
                    VStack {
                        Spacer()
                        HGEmptyState(icon: "film", title: "暂无推荐内容", subtitle: "稍后重试")
                        Spacer()
                    }
                    .transition(.opacity)
                } else {
                    ScrollView(.vertical, showsIndicators: false) {
                        LazyVStack(spacing: 0) {
                            ForEach(items) { drama in
                                let idx = items.firstIndex(where: { $0.id == drama.id }) ?? 0
                                let showVideo = preview.activeSeriesID == drama.seriesID && preview.isReady
                                FeedCardView(
                                    drama: drama,
                                    index: idx,
                                    total: items.count,
                                    isFavorite: library.isFavorite(drama.seriesID),
                                    seenEpisode: library.lastEpisode(for: drama.seriesID),
                                    isAdmin: session.isAdmin,
                                    embyBusy: embyBusyID == drama.seriesID,
                                    previewPlayer: preview.player,
                                    showVideo: showVideo,
                                    onPlay: { openPlayer(drama, startEpisode: nil) },
                                    onDetail: { detailDrama = drama },
                                    onFavorite: { toggleFavorite(drama) },
                                    onShare: { shareDrama = drama },
                                    onEmby: { Task { await addEmby(drama) } }
                                )
                                .frame(width: geo.size.width, height: geo.size.height)
                                .clipped()
                                .id(drama.id)
                            }
                        }
                        .scrollTargetLayout()
                    }
                    .scrollTargetBehavior(.paging)
                    .scrollPosition(id: $currentID)
                    .clipped()
                    .transition(.opacity)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
            .animation(.easeInOut(duration: 0.22), value: loading)
        }
    }

    private func selectCategory(_ cat: HomeCategory) {
        guard cat != selectedCategory else { return }
        Haptics.selection()
        preview.stop(clearHistory: true)
        withAnimation(.spring(response: 0.32, dampingFraction: 0.82)) {
            selectedCategory = cat
        }
    }

    private func loadCategory(_ cat: HomeCategory) async {
        loadGeneration += 1
        let gen = loadGeneration
        preview.stop(clearHistory: true)
        loading = true
        errorMessage = nil
        items = []
        currentID = nil
        do {
            let fetched: [HGDrama]
            switch cat {
            case .recommend:
                fetched = try await APIClient.shared.fetchRank(board: .recommend, limit: 30).items
            case .genre(let genre):
                fetched = try await APIClient.shared.fetchLatest(genre: genre, onlyToday: false, limit: 30).items
            }
            guard !Task.isCancelled, gen == loadGeneration else { return }
            items = fetched
            currentID = fetched.first?.id
        } catch is CancellationError {
            return
        } catch {
            guard gen == loadGeneration else { return }
            errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
        loading = false
    }

    private func schedulePreviewForCurrent() {
        guard isActive, scenePhase == .active, playerRequest == nil, !showSearch,
              !loading, let id = currentID, let drama = items.first(where: { $0.id == id }) else {
            return
        }
        preview.focus(seriesID: drama.seriesID, delay: 0.35)
    }

    private func handleOverlayChange(_ open: Bool) {
        if open {
            preview.pause()
        } else {
            resumePreview()
        }
    }

    private func resumePreview() {
        guard isActive, scenePhase == .active, playerRequest == nil, !showSearch,
              !loading, let id = currentID, let drama = items.first(where: { $0.id == id }) else {
            return
        }
        preview.resumeCurrent(seriesID: drama.seriesID)
    }

    private func shareText(for drama: HGDrama) -> String {
        "《\(drama.title)》 果壳剧场 \(HGURL.defaultBaseURL.absoluteString)/"
    }

    private func openPlayer(_ drama: HGDrama, startEpisode: Int?) {
        Haptics.impact(.light, intensity: 0.5)
        preview.pause()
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

// MARK: - 轻量骨架屏（切分类时占位）

private struct FeedSkeletonView: View {
    @State private var phase: CGFloat = -1.0

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.hgPlayerBg
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(Color.white.opacity(0.07))
                    .frame(width: min(geo.size.width - 88, 230), height: min(geo.size.height * 0.5, 320))
                    .overlay(
                        Image(systemName: "play.rectangle")
                            .font(.system(size: 34, weight: .light))
                            .foregroundStyle(.white.opacity(0.16))
                    )
                VStack(alignment: .leading, spacing: 10) {
                    Spacer()
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(Color.white.opacity(0.13))
                        .frame(width: 150, height: 18)
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(Color.white.opacity(0.09))
                        .frame(width: 230, height: 11)
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(Color.white.opacity(0.09))
                        .frame(width: 180, height: 11)
                    Capsule()
                        .fill(Color.white.opacity(0.12))
                        .frame(width: 112, height: 44)
                        .padding(.top, 4)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                .padding(.horizontal, 18)
                .padding(.bottom, 22)
                LinearGradient(colors: [.clear, .white.opacity(0.06), .clear], startPoint: .leading, endPoint: .trailing)
                    .frame(width: geo.size.width * 0.6, height: geo.size.height)
                    .offset(x: phase * geo.size.width * 1.5)
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
            .onAppear {
                withAnimation(.linear(duration: 1.25).repeatForever(autoreverses: false)) {
                    phase = 1.2
                }
            }
        }
    }
}

// MARK: - 封面（高斯模糊铺底 + 前景 aspectFit 不裁切文字）

private struct FeedCoverImage: View {
    let urlString: String?
    let contentMode: ContentMode

    var body: some View {
        if let raw = urlString, !raw.isEmpty, let url = URL(string: raw) {
            AsyncImage(url: url, transaction: Transaction(animation: .easeInOut(duration: 0.2))) { phase in
                switch phase {
                case .success(let image):
                    image.resizable().aspectRatio(contentMode: contentMode)
                case .failure:
                    CoverPlaceholder()
                case .empty:
                    CoverPlaceholder()
                @unknown default:
                    CoverPlaceholder()
                }
            }
        } else {
            CoverPlaceholder()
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
    let previewPlayer: AVPlayer
    let showVideo: Bool
    let onPlay: () -> Void
    let onDetail: () -> Void
    let onFavorite: () -> Void
    let onShare: () -> Void
    let onEmby: () -> Void

    var body: some View {
        GeometryReader { geo in
            ZStack {
                // 模糊暗化铺底，保证前景海报比例不被裁切
                FeedCoverImage(urlString: bestCover, contentMode: .fill)
                    .frame(width: geo.size.width, height: geo.size.height)
                    .scaleEffect(1.18)
                    .blur(radius: 34, opaque: true)
                    .overlay(Color.black.opacity(0.42))
                    .clipped()

                // 前景完整展示海报（含烫金标题），不裁切左右内容
                FeedCoverImage(urlString: bestCover, contentMode: .fit)
                    .frame(width: geo.size.width, height: geo.size.height)
                    .allowsHitTesting(false)

                if showVideo {
                    FeedVideoLayer(player: previewPlayer)
                        .frame(width: geo.size.width, height: geo.size.height)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }

                LinearGradient(
                    stops: [
                        .init(color: .black.opacity(0.22), location: 0.0),
                        .init(color: .clear, location: 0.16),
                        .init(color: .clear, location: 0.42),
                        .init(color: .black.opacity(0.38), location: 0.64),
                        .init(color: .black.opacity(0.82), location: 0.86),
                        .init(color: .black.opacity(0.96), location: 1.0)
                    ],
                    startPoint: .top, endPoint: .bottom
                )
                .allowsHitTesting(false)

                VStack(spacing: 0) {
                    // 唯一页码指示器 + 热播标识
                    HStack {
                        HStack(spacing: 5) {
                            Circle().fill(Color.white.opacity(0.9)).frame(width: 5, height: 5)
                            Text("正在热播")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.94))
                        }
                        .padding(.horizontal, 10)
                        .frame(height: 24)
                        .background(Color.black.opacity(0.34), in: Capsule())
                        .overlay(Capsule().strokeBorder(.white.opacity(0.10), lineWidth: 0.5))

                        Spacer()

                        Text("\(index + 1) / \(total)")
                            .font(.system(size: 11, weight: .semibold).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.92))
                            .padding(.horizontal, 9)
                            .frame(height: 24)
                            .background(Color.black.opacity(0.34), in: Capsule())
                            .overlay(Capsule().strokeBorder(.white.opacity(0.10), lineWidth: 0.5))
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 12)

                    Spacer(minLength: 8)

                    HStack(alignment: .bottom, spacing: 12) {
                        VStack(alignment: .leading, spacing: 7) {
                            Text(drama.title)
                                .font(.system(size: 18, weight: .semibold, design: .rounded))
                                .foregroundStyle(.white)
                                .lineLimit(2)
                                .shadow(color: .black.opacity(0.45), radius: 4, x: 0, y: 1)

                            HStack(spacing: 5) {
                                if let tag = drama.tags.first, !tag.isEmpty { HGPill(text: tag, dark: true) }
                                if drama.episodeCount > 0 { HGPill(text: "\(drama.episodeCount)集", dark: true) }
                                if let ep = seenEpisode, ep > 1 { HGPill(text: "看到第 \(ep) 集", dark: true) }
                            }

                            if !drama.abstract.isEmpty {
                                Text(drama.abstract)
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(.white.opacity(0.88))
                                    .lineLimit(2)
                                    .lineSpacing(2)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .shadow(color: .black.opacity(0.35), radius: 3, x: 0, y: 1)
                            }

                            Button(action: onPlay) {
                                HStack(spacing: 6) {
                                    Image(systemName: "play.fill").font(.system(size: 12, weight: .bold))
                                    Text("立即观看").font(.system(size: 14, weight: .bold))
                                }
                                .foregroundStyle(.white)
                                .padding(.horizontal, 20)
                                .frame(height: 44)
                                .background(Color.hgBrand, in: Capsule())
                                .shadow(color: .black.opacity(0.25), radius: 8, x: 0, y: 4)
                            }
                            .buttonStyle(PressableButtonStyle(scale: 0.95))
                            .padding(.top, 4)
                        }
                        Spacer(minLength: 8)

                        VStack(spacing: 12) {
                            FeedRailButton(icon: isFavorite ? "star.fill" : "star", label: "追剧", active: isFavorite, action: onFavorite)
                            FeedRailButton(icon: "list.bullet", label: "选集", action: onPlay)
                            FeedRailButton(icon: "info.circle", label: "详情", action: onDetail)
                            FeedRailButton(icon: "square.and.arrow.up", label: "分享", action: onShare)
                            if isAdmin {
                                FeedRailButton(icon: embyBusy ? "hourglass" : "rectangle.stack.badge.plus", label: "入库", action: onEmby)
                            }
                        }
                        .padding(.bottom, 2)
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 14)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { onPlay() }
            .animation(.easeInOut(duration: 0.25), value: showVideo)
            .clipped()
        }
        .clipped()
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
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 38, height: 38)
                .background(.ultraThinMaterial, in: Circle())
                .overlay(
                    Circle().strokeBorder(
                        active ? Color.white.opacity(0.45) : Color.white.opacity(0.16),
                        lineWidth: active ? 1 : 0.6
                    )
                )
        }
        .buttonStyle(PressableButtonStyle(scale: 0.9))
        .accessibilityLabel(label)
    }
}

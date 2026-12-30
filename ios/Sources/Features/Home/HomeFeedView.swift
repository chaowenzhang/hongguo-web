import AVFoundation
import OSLog
import SwiftUI
import UIKit

private let homeFeedLog = Logger(subsystem: "com.chaowenzhang.hongguo", category: "FeedPreview")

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
    let userID: String
    @Environment(SessionStore.self) private var session
    @Environment(UserLibraryStore.self) private var library
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var preview = FeedPreviewCoordinator.shared
    @Namespace private var categoryNS

    @State private var selectedCategory: HomeCategory = .recommend
    @State private var cacheFile: HomeFeedCacheFile?
    @State private var items: [HGDrama] = []
    @State private var loading = true
    @State private var errorMessage: String?
    @State private var currentID: String?
    @State private var loadedCategoryID: String?
    @State private var playerRequest: PlayerRequest?
    @State private var detailDrama: HGDrama?
    @State private var shareDrama: HGDrama?
    @State private var showSearch = false
    @State private var toastText: String?
    @State private var embyBusyID: String?
    @State private var loadGeneration = 0
    @State private var hasUserScrolled = false
    @State private var scrollResetToken = 0
    @State private var scrollAnchorToken = 0

    init(isActive: Bool, userID: String) {
        self.isActive = isActive
        self.userID = userID
        let baseURL = APIClient.shared.baseURL
        let loaded = HomeFeedCache.shared.load(baseURL: baseURL, userID: userID)
        var initialFile = loaded
        var initialItems: [HGDrama] = []
        var initialID: String?
        var initialLoading = true
        var initialLoadedCat: String?
        if var file = loaded,
           let cached = file.categories[HomeCategory.recommend.id],
           !cached.items.isEmpty {
            let result = HomeFeedShuffler.order(
                pool: cached.items,
                shownIDs: Set(cached.shownIDs),
                lastFirstID: cached.lastFirstID
            )
            file.categories[HomeCategory.recommend.id] = HomeFeedCategoryCache(
                items: cached.items,
                shownIDs: Array(result.shownIDs),
                lastFirstID: result.lastFirstID,
                updatedAt: Date()
            )
            initialFile = file
            initialItems = result.order
            initialID = result.order.first?.id
            initialLoading = false
            initialLoadedCat = HomeCategory.recommend.id
        }
        _cacheFile = State(initialValue: initialFile)
        _items = State(initialValue: initialItems)
        _currentID = State(initialValue: initialID)
        _loading = State(initialValue: initialLoading)
        _loadedCategoryID = State(initialValue: initialLoadedCat)
    }

    var body: some View {
        VStack(spacing: 6) {
            categoryBar
            feedArea
        }
        .background(Color.hgPlayerBg.ignoresSafeArea())
        .task(id: selectedCategory.id) {
            await loadCategory(selectedCategory)
        }
        .onChange(of: currentID) { _, newID in
            if let newID, newID != items.first?.id {
                hasUserScrolled = true
            }
            markShownIfNeeded(newID)
            schedulePreviewForCurrent()
            schedulePreloadSoon()
        }
        .onChange(of: isActive) { _, active in
            if active {
                scrollAnchorToken += 1
                schedulePreviewForCurrent()
                schedulePreloadSoon()
            } else {
                preview.stop(clearHistory: true)
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                scrollAnchorToken += 1
                if isActive, playerRequest == nil {
                    resumePreview()
                    schedulePreloadSoon()
                }
            } else {
                preview.pause()
                if phase == .background {
                    HomeFeedCache.shared.flush()
                    FeedEpisodeCache.shared.flush()
                }
            }
        }
        .onChange(of: playerRequest) { _, req in
            if req != nil {
                preview.pause()
            } else {
                scrollAnchorToken += 1
                resumePreview()
                schedulePreloadSoon()
            }
        }
        .onChange(of: loading) { _, isLoading in
            if !isLoading {
                scrollAnchorToken += 1
                schedulePreviewForCurrent()
                schedulePreloadSoon()
            }
        }
        .onAppear {
            scrollAnchorToken += 1
            if isActive, playerRequest == nil {
                schedulePreviewForCurrent()
                schedulePreloadSoon()
            }
        }
        .onDisappear {
            if playerRequest == nil { preview.stop(clearHistory: true) }
            HomeFeedCache.shared.flush()
            FeedEpisodeCache.shared.flush()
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
                    refreshCurrentCategory()
                } label: { Label("换一批", systemImage: "shuffle") }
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
                        HGErrorBanner(message: errorMessage, retry: { Task { await loadCategory(selectedCategory, forceNetworkRefresh: true) } })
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
                    ScrollViewReader { proxy in
                        ScrollView(.vertical, showsIndicators: false) {
                            LazyVStack(spacing: 0) {
                                ForEach(items) { drama in
                                    let idx = items.firstIndex(where: { $0.id == drama.id }) ?? 0
                                    let isCurrent = preview.activeSeriesID == drama.seriesID
                                    let showVideo = isCurrent && preview.isReady
                                    let failure = preview.failedSeriesID == drama.seriesID ? preview.failureText : nil
                                    FeedCardView(
                                        drama: drama,
                                        index: idx,
                                        total: items.count,
                                        isFavorite: library.isFavorite(drama.seriesID),
                                        seenEpisode: library.lastEpisode(for: drama.seriesID),
                                        isAdmin: session.isAdmin,
                                        embyBusy: embyBusyID == drama.seriesID,
                                        previewPlayer: preview.currentPlayer,
                                        isCurrent: isCurrent,
                                        showVideo: showVideo,
                                        failureText: failure,
                                        onRetry: {
                                            Haptics.impact(.light, intensity: 0.5)
                                            preview.retry(seriesID: drama.seriesID)
                                        },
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
                        .frame(width: geo.size.width, height: geo.size.height)
                        .scrollTargetBehavior(.paging)
                        .scrollPosition(id: $currentID, anchor: .top)
                        .clipped()
                        .onChange(of: scrollAnchorToken) { _, _ in
                            guard let target = currentID else { return }
                            DispatchQueue.main.async {
                                withTransaction(Transaction(animation: nil)) {
                                    proxy.scrollTo(target, anchor: .top)
                                }
                                // Tab 切回 / 安全区变化后延迟再锚定一次，确保整页对齐页顶
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                                    if currentID == target {
                                        withTransaction(Transaction(animation: nil)) {
                                            proxy.scrollTo(target, anchor: .top)
                                        }
                                    }
                                }
                            }
                        }
                    }
                    .id("\(selectedCategory.id)-\(scrollResetToken)")
                    .transition(.opacity)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
            .animation(.easeInOut(duration: 0.22), value: loading)
            .onChange(of: geo.size.height) { _, _ in
                scrollAnchorToken += 1
            }
        }
    }

    private func selectCategory(_ cat: HomeCategory) {
        guard cat != selectedCategory else { return }
        Haptics.selection()
        preview.stop(clearHistory: true)
        let cached = cacheFile?.categories[cat.id]
        withAnimation(.spring(response: 0.32, dampingFraction: 0.82)) {
            selectedCategory = cat
        }
        if let cached, !cached.items.isEmpty {
            let result = HomeFeedShuffler.order(
                pool: cached.items,
                shownIDs: Set(cached.shownIDs),
                lastFirstID: cached.lastFirstID
            )
            applyOrder(result.order, cat: cat, pool: cached.items, shownIDs: result.shownIDs, lastFirstID: result.lastFirstID, keepCurrentPage: false)
            loading = false
            errorMessage = nil
        } else {
            loadedCategoryID = cat.id
            items = []
            currentID = nil
            loading = true
            errorMessage = nil
            hasUserScrolled = false
            scrollResetToken += 1
        }
    }

    private func refreshCurrentCategory() {
        Haptics.impact(.light, intensity: 0.5)
        preview.stop(clearHistory: true)
        Task { await loadCategory(selectedCategory, forceNetworkRefresh: true) }
    }

    private func loadCategory(_ cat: HomeCategory, forceNetworkRefresh: Bool = false) async {
        loadGeneration += 1
        let gen = loadGeneration
        let baseURL = APIClient.shared.baseURL
        if cacheFile == nil {
            cacheFile = HomeFeedCache.shared.load(baseURL: baseURL, userID: userID)
        }
        let cached = cacheFile?.categories[cat.id]
        let hasCache = !(cached?.items.isEmpty ?? true)
        let isSame = loadedCategoryID == cat.id

        if !isSame {
            loadedCategoryID = cat.id
            if hasCache, let cached {
                let result = HomeFeedShuffler.order(
                    pool: cached.items,
                    shownIDs: Set(cached.shownIDs),
                    lastFirstID: cached.lastFirstID
                )
                applyOrder(result.order, cat: cat, pool: cached.items, shownIDs: result.shownIDs, lastFirstID: result.lastFirstID, keepCurrentPage: false)
                loading = false
                errorMessage = nil
            } else {
                items = []
                currentID = nil
                loading = true
                errorMessage = nil
            }
        } else if items.isEmpty {
            if hasCache, let cached {
                let result = HomeFeedShuffler.order(
                    pool: cached.items,
                    shownIDs: Set(cached.shownIDs),
                    lastFirstID: cached.lastFirstID
                )
                applyOrder(result.order, cat: cat, pool: cached.items, shownIDs: result.shownIDs, lastFirstID: result.lastFirstID, keepCurrentPage: false)
                loading = false
                errorMessage = nil
            } else {
                loading = true
                errorMessage = nil
            }
        }
        markShownIfNeeded(currentID)
        if cacheFile != nil { persistCache() }

        do {
            let fetched: [HGDrama]
            switch cat {
            case .recommend:
                fetched = try await APIClient.shared.fetchRank(
                    board: .recommend,
                    limit: HomeFeedShuffler.maxItems,
                    refresh: forceNetworkRefresh
                ).items
            case .genre(let genre):
                fetched = try await APIClient.shared.fetchLatest(
                    genre: genre,
                    onlyToday: false,
                    limit: HomeFeedShuffler.maxItems,
                    refresh: forceNetworkRefresh
                ).items
            }
            guard !Task.isCancelled, gen == loadGeneration, selectedCategory == cat else { return }
            let pool = Array(fetched.prefix(HomeFeedShuffler.maxItems))
            guard !pool.isEmpty else {
                if items.isEmpty {
                    loading = false
                    errorMessage = "暂无内容，请稍后重试"
                } else {
                    loading = false
                    showToast("暂无新内容，已保留当前列表")
                    schedulePreviewSoon()
                    schedulePreloadSoon()
                }
                return
            }
            let state = cacheFile?.categories[cat.id]
            let result = HomeFeedShuffler.order(
                pool: pool,
                shownIDs: Set(state?.shownIDs ?? []),
                lastFirstID: state?.lastFirstID
            )
            applyOrder(result.order, cat: cat, pool: pool, shownIDs: result.shownIDs, lastFirstID: result.lastFirstID, keepCurrentPage: !forceNetworkRefresh)
            loading = false
            errorMessage = nil
        } catch is CancellationError {
            return
        } catch {
            guard gen == loadGeneration, selectedCategory == cat else { return }
            if items.isEmpty {
                loading = false
                errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            } else {
                loading = false
                showToast("网络不佳，已展示缓存内容")
                schedulePreviewSoon()
                schedulePreloadSoon()
            }
        }
    }

    private func applyOrder(
        _ order: [HGDrama],
        cat: HomeCategory,
        pool: [HGDrama],
        shownIDs: Set<String>,
        lastFirstID: String?,
        keepCurrentPage: Bool
    ) {
        loadedCategoryID = cat.id
        let baseURL = APIClient.shared.baseURL
        var file = cacheFile ?? HomeFeedCacheFile(
            schemaVersion: HomeFeedCacheFile.currentSchemaVersion,
            baseURL: baseURL.absoluteString,
            userID: userID,
            updatedAt: Date(),
            categories: [:]
        )
        file.schemaVersion = HomeFeedCacheFile.currentSchemaVersion
        file.baseURL = baseURL.absoluteString
        file.userID = userID
        file.updatedAt = Date()
        file.categories[cat.id] = HomeFeedCategoryCache(
            items: pool,
            shownIDs: Array(shownIDs),
            lastFirstID: lastFirstID,
            updatedAt: Date()
        )
        cacheFile = file
        persistCache()

        let oldID = currentID
        let canKeep = keepCurrentPage && hasUserScrolled && oldID != nil && order.contains(where: { $0.id == oldID })
        let newID: String?
        if canKeep {
            newID = oldID
        } else {
            newID = order.first?.id
        }
        items = order
        currentID = newID
        if canKeep {
            // 用户已翻页：保持当前卡片并锚定到页顶
            scrollAnchorToken += 1
            schedulePreviewSoon()
        } else {
            // 冷启动/切分类/换一批/未滚动时：重建 ScrollView 从洗牌后的第 1 项整页开始
            hasUserScrolled = false
            scrollResetToken += 1
            schedulePreviewSoon()
        }
        schedulePreloadSoon()
        markShownIfNeeded(newID)
    }

    private func schedulePreviewSoon() {
        DispatchQueue.main.async {
            schedulePreviewForCurrent()
        }
    }

    private func markShownIfNeeded(_ seriesID: String?) {
        guard let seriesID, !seriesID.isEmpty else { return }
        let catID = loadedCategoryID ?? selectedCategory.id
        guard var file = cacheFile, var category = file.categories[catID] else { return }
        if category.shownIDs.contains(seriesID) { return }
        let poolIDs = Set(category.items.map(\.seriesID))
        var shown = Set(category.shownIDs)
        shown.insert(seriesID)
        category.shownIDs = Array(shown.intersection(poolIDs))
        category.updatedAt = Date()
        file.categories[catID] = category
        file.updatedAt = Date()
        cacheFile = file
        persistCache()
    }

    private func persistCache() {
        guard let file = cacheFile else { return }
        HomeFeedCache.shared.scheduleSave(file, baseURL: APIClient.shared.baseURL, userID: userID)
    }

    private func schedulePreviewForCurrent() {
        guard isActive else { homeFeedLog.info("schedule skip: not active"); return }
        guard scenePhase == .active else { homeFeedLog.info("schedule skip: scenePhase=\(String(describing: scenePhase))"); return }
        guard playerRequest == nil, !showSearch else { homeFeedLog.info("schedule skip: overlay/player open"); return }
        guard !loading else { homeFeedLog.info("schedule skip: loading"); return }
        guard let id = currentID, let drama = items.first(where: { $0.id == id }) else {
            homeFeedLog.info("schedule skip: no current item id=\(currentID ?? "nil") items=\(items.count)")
            return
        }
        if preview.activeSeriesID == drama.seriesID { return }
        homeFeedLog.info("schedule focus series=\(drama.seriesID) title=\(drama.title, privacy: .public)")
        preview.focus(seriesID: drama.seriesID, delay: 0.12)
    }

    private func schedulePreloadSoon() {
        DispatchQueue.main.async {
            preloadNextForCurrent()
        }
    }

    private func preloadNextForCurrent() {
        guard isActive, scenePhase == .active, playerRequest == nil, !showSearch, !loading,
              let id = currentID, let idx = items.firstIndex(where: { $0.id == id }) else { return }
        let nextIdx: Int?
        if idx + 1 < items.count {
            nextIdx = idx + 1
        } else if idx - 1 >= 0 {
            nextIdx = idx - 1
        } else {
            nextIdx = nil
        }
        guard let nextIdx else { return }
        let next = items[nextIdx]
        guard next.seriesID != items[idx].seriesID else { return }
        preview.preload(seriesID: next.seriesID)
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
        schedulePreloadSoon()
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

// MARK: - 轻量骨架屏（无缓存时切分类占位）

private struct FeedSkeletonView: View {
    @State private var phase: CGFloat = -1.0

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.hgPlayerBg
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(Color.white.opacity(0.07))
                    .frame(width: min(geo.size.width - 88, 230), height: min(geo.size.height * 0.5, 320))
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

// MARK: - 首页卡片（视频预览全屏铺满，无静态海报/无红色 CTA）

private struct FeedVideoPlaceholder: View {
    var body: some View {
        ZStack {
            LinearGradient(
                colors: [Color(hex: 0x221C1D), Color(hex: 0x141112), Color(hex: 0x0B0A0B)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            RadialGradient(
                colors: [Color.white.opacity(0.05), .clear],
                center: .center,
                startRadius: 16,
                endRadius: 280
            )
        }
    }
}

// MARK: - 播放失败兜底（仅失败时展示：高斯模糊 + 暗化封面，不显示清晰带字海报）

private struct FeedBlurredCoverFallback: View {
    let urlString: String?

    var body: some View {
        GeometryReader { geo in
            if let raw = urlString, !raw.isEmpty, let url = URL(string: raw) {
                AsyncImage(url: url, transaction: Transaction(animation: .easeInOut(duration: 0.2))) { phase in
                    switch phase {
                    case .success(let image):
                        image.resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: geo.size.width, height: geo.size.height)
                            .scaleEffect(1.22)
                            .blur(radius: 38, opaque: true)
                            .overlay(Color.black.opacity(0.62))
                    case .failure, .empty:
                        Color.hgPlayerBg
                    @unknown default:
                        Color.hgPlayerBg
                    }
                }
                .frame(width: geo.size.width, height: geo.size.height)
                .clipped()
            } else {
                Color.hgPlayerBg
            }
        }
        .clipped()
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
    let isCurrent: Bool
    let showVideo: Bool
    let failureText: String?
    let onRetry: () -> Void
    let onPlay: () -> Void
    let onDetail: () -> Void
    let onFavorite: () -> Void
    let onShare: () -> Void
    let onEmby: () -> Void

    private var bestCover: String? {
        if !drama.horizCover.isEmpty { return drama.horizCover }
        return drama.cover.isEmpty ? nil : drama.cover
    }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                // 视频未就绪/失败时仅展示纯深色占位
                FeedVideoPlaceholder()
                    .frame(width: geo.size.width, height: geo.size.height)

                // 仅当前卡片保留 AVPlayerLayer（未 ready 时透明），避免条件创建层错过首帧
                if isCurrent {
                    if failureText != nil {
                        FeedBlurredCoverFallback(urlString: bestCover)
                            .frame(width: geo.size.width, height: geo.size.height)
                            .clipped()
                            .transition(.opacity)
                    }
                    FeedVideoLayer(player: previewPlayer)
                        .frame(width: geo.size.width, height: geo.size.height)
                        .clipped()
                        .allowsHitTesting(false)
                        .opacity(showVideo ? 1 : 0)
                        .animation(.easeInOut(duration: 0.25), value: showVideo)
                }

                LinearGradient(
                    stops: [
                        .init(color: .black.opacity(0.26), location: 0.0),
                        .init(color: .clear, location: 0.15),
                        .init(color: .clear, location: 0.45),
                        .init(color: .black.opacity(0.34), location: 0.66),
                        .init(color: .black.opacity(0.80), location: 0.87),
                        .init(color: .black.opacity(0.96), location: 1.0)
                    ],
                    startPoint: .top, endPoint: .bottom
                )
                .allowsHitTesting(false)

                // 点击画面/卡片主体进全屏播放；位于右侧按钮层之下，互不冲突
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { onPlay() }

                VStack(spacing: 0) {
                    HStack(spacing: 8) {
                        if let failureText {
                            Button(action: onRetry) {
                                HStack(spacing: 4) {
                                    Text(failureText)
                                        .font(.system(size: 10.5, weight: .medium))
                                        .lineLimit(1)
                                    Image(systemName: "arrow.clockwise")
                                        .font(.system(size: 10, weight: .semibold))
                                }
                                .foregroundStyle(.white.opacity(0.88))
                                .padding(.horizontal, 9)
                                .frame(height: 24)
                                .background(Color.black.opacity(0.42), in: Capsule())
                                .overlay(Capsule().strokeBorder(.white.opacity(0.12), lineWidth: 0.5))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("重试预览")
                        }
                        Spacer(minLength: 0)
                        Text("\(index + 1) / \(total)")
                            .font(.system(size: 11, weight: .semibold).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.92))
                            .padding(.horizontal, 9)
                            .frame(height: 24)
                            .background(Color.black.opacity(0.34), in: Capsule())
                            .overlay(Capsule().strokeBorder(.white.opacity(0.10), lineWidth: 0.5))
                            .allowsHitTesting(false)
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 12)

                    Spacer(minLength: 8)

                    HStack(alignment: .bottom, spacing: 12) {
                        VStack(alignment: .leading, spacing: 7) {
                            Text(drama.title)
                                .font(.system(size: 17, weight: .semibold, design: .rounded))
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
                        }
                        .allowsHitTesting(false)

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
            .animation(.easeInOut(duration: 0.25), value: showVideo)
            .clipped()
        }
        .clipped()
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

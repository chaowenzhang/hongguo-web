import SwiftUI

enum TheaterChannel: String, CaseIterable, Identifiable {
    case recommend = "推荐"
    case hot = "热播"
    case new = "新剧"
    case latest = "最新"
    case browse = "筛选"
    var id: String { rawValue }
}

struct TheaterView: View {
    @Environment(UserLibraryStore.self) private var library
    @State private var channel: TheaterChannel = .recommend
    @State private var showSearch = false
    @State private var playerRequest: PlayerRequest?

    var body: some View {
        VStack(spacing: 0) {
            header
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 22) {
                    ForEach(TheaterChannel.allCases) { ch in
                        HGChannelChip(title: ch.rawValue, selected: channel == ch) {
                            guard channel != ch else { return }
                            Haptics.selection()
                            withAnimation(.easeInOut(duration: 0.2)) { channel = ch }
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
            }

            Group {
                switch channel {
                case .recommend:
                    RankGridView(board: .recommend, onOpen: openPlayer)
                case .hot:
                    RankGridView(board: .hot, onOpen: openPlayer)
                case .new:
                    RankGridView(board: .new, onOpen: openPlayer)
                case .latest:
                    LatestGridView(onOpen: openPlayer)
                case .browse:
                    BrowseGridView(onOpen: openPlayer)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color.hgBg.ignoresSafeArea())
        .sheet(isPresented: $showSearch) {
            SearchSheetView()
        }
        .fullScreenCover(item: $playerRequest) { req in
            PlayerHostView(request: req)
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            HStack(spacing: 7) {
                BrandMark(size: 28)
                BrandTitle(size: 18)
            }
            Button {
                Haptics.impact(.light, intensity: 0.5)
                showSearch = true
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Color.hgMuted)
                    Text("搜索剧名…")
                        .font(.system(size: 14))
                        .foregroundStyle(Color.hgMuted)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 13)
                .frame(height: 38)
                .background(Color.hgSurfaceSoft, in: Capsule())
            }
            .buttonStyle(PressableButtonStyle(scale: 0.98))
            .accessibilityLabel("搜索")
        }
        .padding(.horizontal, 14)
        .padding(.top, 4)
    }

    private func openPlayer(_ drama: HGDrama) {
        Haptics.impact(.light, intensity: 0.5)
        playerRequest = PlayerRequest(seriesID: drama.seriesID, title: drama.title, cover: drama.cover, copyright: drama.copyright)
    }
}

@MainActor
private func seenText(_ drama: HGDrama, library: UserLibraryStore) -> String? {
    guard let ep = library.lastEpisode(for: drama.seriesID), ep > 1 else { return nil }
    return "看到第 \(ep) 集"
}

// MARK: - Rank Grid

private struct RankGridView: View {
    let board: HGRankBoard
    let onOpen: (HGDrama) -> Void

    @Environment(UserLibraryStore.self) private var library
    @State private var items: [HGDrama] = []
    @State private var loading = true
    @State private var loadingMore = false
    @State private var errorMessage: String?
    @State private var hasMore = false
    @State private var nextOffset = 0

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                HGSectionHeader(title: board.displayName, trailing: items.isEmpty ? nil : "\(items.count) 部")
                    .padding(.horizontal, 4)
                if loading {
                    HGSkeletonGrid(count: 9)
                } else if let errorMessage {
                    HGErrorBanner(message: errorMessage, retry: { Task { await load(reset: true) } })
                } else if items.isEmpty {
                    HGEmptyState(icon: "list.number", title: "榜单暂无内容", subtitle: "稍后再来看看")
                } else {
                    grid
                    if hasMore {
                        HGLoadMoreButton(loading: loadingMore) {
                            loadingMore = true
                            Task { await load(reset: false) }
                        }
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 110)
        }
        .refreshable { await load(reset: true, refresh: true) }
        .task(id: board.rawValue) { await load(reset: true) }
    }

    private var grid: some View {
        let cols = Array(repeating: GridItem(.flexible(), spacing: 10, alignment: .top), count: 3)
        return LazyVGrid(columns: cols, spacing: 16) {
            ForEach(items) { drama in
                HGPosterCard(
                    title: drama.title,
                    cover: drama.cover,
                    badge: drama.rank.map { "TOP \($0)" } ?? drama.tags.first,
                    episodeCount: drama.episodeCount,
                    subtitle: drama.tags.dropFirst().joined(separator: " · "),
                    seenText: seenText(drama, library: library),
                    onTap: { onOpen(drama) }
                )
            }
        }
    }

    private func load(reset: Bool, refresh: Bool = false) async {
        if reset { loading = true; errorMessage = nil }
        do {
            let page = try await APIClient.shared.fetchRank(board: board, limit: 30, offset: reset ? 0 : nextOffset, refresh: refresh)
            if reset { items = page.items } else {
                let existing = Set(items.map(\.seriesID))
                items.append(contentsOf: page.items.filter { !existing.contains($0.seriesID) })
            }
            hasMore = page.hasMore && !page.items.isEmpty
            nextOffset = page.nextOffset ?? items.count
        } catch is CancellationError {
            return
        } catch {
            if reset { errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription }
        }
        loading = false
        loadingMore = false
    }
}

// MARK: - Latest Grid

private struct LatestGridView: View {
    let onOpen: (HGDrama) -> Void
    @Environment(UserLibraryStore.self) private var library
    @State private var genre: HGGenre = .shortPlay
    @State private var onlyToday = true
    @State private var items: [HGDrama] = []
    @State private var loading = true
    @State private var loadingMore = false
    @State private var errorMessage: String?
    @State private var hasMore = false
    @State private var nextOffset = 0

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                HGSectionHeader(title: "最新上架", trailing: items.isEmpty ? nil : "\(items.count) 部")
                    .padding(.horizontal, 4)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(HGGenre.allCases, id: \.rawValue) { g in
                            chip(g.displayName, selected: genre == g) {
                                genre = g
                                Task { await load(reset: true) }
                            }
                        }
                        chip("仅今日", selected: onlyToday) {
                            onlyToday.toggle()
                            Task { await load(reset: true) }
                        }
                    }
                    .padding(.horizontal, 2)
                }
                if loading {
                    HGSkeletonGrid(count: 9)
                } else if let errorMessage {
                    HGErrorBanner(message: errorMessage, retry: { Task { await load(reset: true) } })
                } else if items.isEmpty {
                    HGEmptyState(icon: "clock", title: "暂无最新上架", subtitle: "试试切换分类或关闭「仅今日」")
                } else {
                    grid
                    if hasMore {
                        HGLoadMoreButton(loading: loadingMore) {
                            loadingMore = true
                            Task { await load(reset: false) }
                        }
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 110)
        }
        .refreshable { await load(reset: true, refresh: true) }
        .task { await load(reset: true) }
    }

    private func chip(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button { Haptics.selection(); action() } label: {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(selected ? Color.hgBrandDeep : Color.hgTextDim)
                .padding(.horizontal, 13).padding(.vertical, 7)
                .background(selected ? Color(hex: 0xFFF0EB) : Color.hgSurface, in: Capsule())
                .overlay(Capsule().strokeBorder(selected ? Color.hgBrand.opacity(0.35) : Color.hgLine, lineWidth: 1))
        }
        .buttonStyle(PressableButtonStyle(scale: 0.95))
    }

    private var grid: some View {
        let cols = Array(repeating: GridItem(.flexible(), spacing: 10, alignment: .top), count: 3)
        return LazyVGrid(columns: cols, spacing: 16) {
            ForEach(items) { drama in
                HGPosterCard(
                    title: drama.title,
                    cover: drama.cover,
                    badge: drama.tags.first ?? (drama.today == true ? "新剧" : nil),
                    episodeCount: drama.episodeCount,
                    subtitle: drama.tags.dropFirst().joined(separator: " · "),
                    seenText: seenText(drama, library: library),
                    onTap: { onOpen(drama) }
                )
            }
        }
    }

    private func load(reset: Bool, refresh: Bool = false) async {
        if reset { loading = true; errorMessage = nil }
        do {
            let offset = reset ? 0 : nextOffset
            let seen = reset ? [] : items.map(\.seriesID)
            let page = try await APIClient.shared.fetchLatest(genre: genre, onlyToday: onlyToday, limit: 60, offset: offset, seen: seen, refresh: refresh)
            if reset { items = page.items } else {
                let existing = Set(items.map(\.seriesID))
                items.append(contentsOf: page.items.filter { !existing.contains($0.seriesID) })
            }
            hasMore = page.hasMore && !page.items.isEmpty
            nextOffset = page.nextOffset ?? items.count
        } catch is CancellationError {
            return
        } catch {
            if reset { errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription }
        }
        loading = false
        loadingMore = false
    }
}

// MARK: - Browse / Filter Grid

private struct BrowseGridView: View {
    let onOpen: (HGDrama) -> Void
    @Environment(UserLibraryStore.self) private var library
    @State private var genre: HGGenre = .shortPlay
    @State private var rows: [HGFilterRow] = []
    @State private var selectedThemes: Set<String> = []
    @State private var selectedDays: String?
    @State private var sort = "online_time"
    @State private var items: [HGDrama] = []
    @State private var loading = true
    @State private var errorMessage: String?
    @State private var hasMore = false
    @State private var nextOffset = 0
    @State private var loadingMore = false

    private var themeItems: [HGFilterItem] {
        rows.first(where: { $0.type == "theme" })?.items ?? []
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                HGSectionHeader(title: "筛选浏览", trailing: items.isEmpty ? nil : "\(items.count) 部")
                    .padding(.horizontal, 4)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(HGGenre.allCases, id: \.rawValue) { g in
                            filterChip(g.displayName, selected: genre == g) {
                                genre = g
                                selectedThemes = []
                                selectedDays = nil
                                Task { await reloadAll() }
                            }
                        }
                    }
                    .padding(.horizontal, 2)
                }

                VStack(alignment: .leading, spacing: 10) {
                    if !themeItems.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(themeItems.indices, id: \.self) { idx in
                                    let item = themeItems[idx]
                                    let name = item.name ?? ""
                                    let key = item.id ?? name
                                    filterChip(name, selected: selectedThemes.contains(key)) {
                                        if selectedThemes.contains(key) { selectedThemes.remove(key) } else { selectedThemes.insert(key) }
                                    }
                                }
                            }
                            .padding(.horizontal, 2)
                        }
                    }
                    HStack(spacing: 8) {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(["7", "14", "30", "90"], id: \.self) { d in
                                    filterChip("\(d)天内", selected: selectedDays == d) {
                                        selectedDays = selectedDays == d ? nil : d
                                    }
                                }
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    HStack(spacing: 8) {
                        filterChip("最新", selected: sort == "online_time") { sort = "online_time" }
                        filterChip("最热", selected: sort == "hot_score") { sort = "hot_score" }
                        Spacer()
                        Button {
                            Task { await load(reset: true) }
                        } label: {
                            Text("应用筛选")
                                .font(.system(size: 13, weight: .bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 16).frame(height: 36)
                                .background(Color.hgBrandGradient, in: Capsule())
                                .shadow(color: Color.hgBrand.opacity(0.25), radius: 8, x: 0, y: 4)
                        }
                        .buttonStyle(PressableButtonStyle(scale: 0.95))
                    }
                }
                .padding(12)
                .background(Color.hgSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color.hgLine, lineWidth: 1))

                if loading {
                    HGSkeletonGrid(count: 9)
                } else if let errorMessage {
                    HGErrorBanner(message: errorMessage, retry: { Task { await load(reset: true) } })
                } else if items.isEmpty {
                    HGEmptyState(icon: "line.3.horizontal.decrease.circle", title: "没有符合条件的剧集", subtitle: "调整主题、天数或排序后再试")
                } else {
                    grid
                    if hasMore {
                        HGLoadMoreButton(loading: loadingMore) {
                            loadingMore = true
                            Task { await load(reset: false) }
                        }
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 110)
        }
        .refreshable { await reloadAll() }
        .task { await reloadAll() }
    }

    private func filterChip(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button { Haptics.selection(); action() } label: {
            Text(title)
                .font(.system(size: 12.5, weight: selected ? .bold : .semibold))
                .foregroundStyle(selected ? Color.hgBrandDeep : Color.hgTextDim)
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(selected ? Color(hex: 0xFFF0EB) : Color.hgSurface, in: Capsule())
                .overlay(Capsule().strokeBorder(selected ? Color.hgBrand.opacity(0.35) : Color.hgLine, lineWidth: 1))
        }
        .buttonStyle(PressableButtonStyle(scale: 0.95))
    }

    private var grid: some View {
        let cols = Array(repeating: GridItem(.flexible(), spacing: 10, alignment: .top), count: 3)
        return LazyVGrid(columns: cols, spacing: 16) {
            ForEach(items) { drama in
                HGPosterCard(
                    title: drama.title,
                    cover: drama.cover,
                    badge: drama.tags.first,
                    episodeCount: drama.episodeCount,
                    subtitle: drama.tags.dropFirst().joined(separator: " · "),
                    seenText: seenText(drama, library: library),
                    onTap: { onOpen(drama) }
                )
            }
        }
    }

    private func reloadAll() async {
        loading = true
        errorMessage = nil
        do {
            let f = try await APIClient.shared.fetchFilters(genre: genre)
            rows = f.rows
        } catch {
            rows = []
        }
        await load(reset: true, skipLoadingToggle: true)
    }

    private func load(reset: Bool, skipLoadingToggle: Bool = false) async {
        if reset && !skipLoadingToggle { loading = true; errorMessage = nil }
        do {
            let offset = reset ? 0 : nextOffset
            let seen = reset ? [] : items.map(\.seriesID)
            let page = try await APIClient.shared.browse(genre: genre, theme: Array(selectedThemes), sort: sort, days: selectedDays, limit: 60, offset: offset, seen: seen)
            if reset { items = page.items } else {
                let existing = Set(items.map(\.seriesID))
                items.append(contentsOf: page.items.filter { !existing.contains($0.seriesID) })
            }
            hasMore = page.hasMore && !page.items.isEmpty
            nextOffset = page.nextOffset ?? items.count
        } catch is CancellationError {
            return
        } catch {
            if reset { errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription }
        }
        loading = false
        loadingMore = false
    }
}

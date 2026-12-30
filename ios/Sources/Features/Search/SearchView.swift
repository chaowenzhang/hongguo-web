import SwiftUI

struct SearchSheetView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(UserLibraryStore.self) private var library
    @State private var query = ""
    @State private var submittedQuery = ""
    @State private var results: [HGDrama] = []
    @State private var loading = false
    @State private var loadingMore = false
    @State private var hasMore = false
    @State private var nextOffset = 0
    @State private var errorMessage: String?
    @State private var playerRequest: PlayerRequest?
    @FocusState private var searchFocused: Bool

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 10, alignment: .top), count: 3)

    var body: some View {
        NavigationStack {
            ZStack {
                Color.hgBg.ignoresSafeArea()
                VStack(spacing: 0) {
                    searchBar
                        .padding(.horizontal, 16)
                        .padding(.top, 6)
                        .padding(.bottom, 10)

                    if loading {
                        HGSkeletonGrid(count: 9)
                        Spacer()
                    } else if let errorMessage {
                        Spacer()
                        HGErrorBanner(message: errorMessage, retry: { Task { await runSearch(query: submittedQuery, reset: true) } })
                        Spacer()
                    } else if submittedQuery.isEmpty {
                        Spacer()
                        HGEmptyState(icon: "magnifyingglass", title: "搜索你想看的短剧", subtitle: "输入剧名后按搜索，支持搜索全站剧集")
                        Spacer()
                    } else if results.isEmpty {
                        Spacer()
                        HGEmptyState(icon: "magnifyingglass", title: "没有找到相关剧集", subtitle: "换个关键词试试")
                        Spacer()
                    } else {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 12) {
                                HGSectionHeader(title: "搜索「\(submittedQuery)」", trailing: "\(results.count) 个结果")
                                LazyVGrid(columns: columns, spacing: 16) {
                                    ForEach(results) { drama in
                                        HGPosterCard(
                                            title: drama.title,
                                            cover: drama.cover,
                                            badge: drama.tags.first,
                                            episodeCount: drama.episodeCount,
                                            subtitle: drama.tags.dropFirst().joined(separator: " · "),
                                            seenText: seenText(for: drama),
                                            onTap: { open(drama) }
                                        )
                                    }
                                }
                                if hasMore {
                                    Button {
                                        Task { await loadMore() }
                                    } label: {
                                        HStack(spacing: 6) {
                                            if loadingMore { ProgressView().tint(Color.hgBrand) }
                                            Text(loadingMore ? "加载中…" : "加载更多")
                                                .font(.system(size: 13.5, weight: .bold))
                                                .foregroundStyle(Color.hgBrand)
                                        }
                                        .frame(maxWidth: .infinity).frame(height: 42)
                                        .background(Color.hgSurface, in: Capsule())
                                        .overlay(Capsule().strokeBorder(Color.hgLine, lineWidth: 1))
                                    }
                                    .buttonStyle(PressableButtonStyle(scale: 0.97))
                                    .disabled(loadingMore)
                                    .padding(.top, 4)
                                }
                            }
                            .padding(.horizontal, 12)
                            .padding(.bottom, 24)
                        }
                    }
                }
            }
            .navigationTitle("搜索")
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
            .fullScreenCover(item: $playerRequest) { req in
                PlayerHostView(request: req)
            }
            .task {
                try? await Task.sleep(nanoseconds: 180_000_000)
                searchFocused = true
            }
        }
        .preferredColorScheme(.light)
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color.hgMuted)
                TextField("搜索剧名…", text: $query)
                    .font(.system(size: 15))
                    .foregroundStyle(Color.hgText)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                    .focused($searchFocused)
                    .onSubmit { submit() }
                if !query.isEmpty {
                    Button {
                        query = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 16))
                            .foregroundStyle(Color.hgMuted.opacity(0.7))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 13)
            .frame(height: 42)
            .background(Color.hgSurfaceSoft, in: Capsule())

            Button(action: submit) {
                Text("搜索")
                    .font(.system(size: 13.5, weight: .bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 15).frame(height: 42)
                    .background(Color.hgBrand, in: Capsule())
                    .shadow(color: Color.hgBrand.opacity(0.25), radius: 7, x: 0, y: 4)
            }
            .buttonStyle(PressableButtonStyle(scale: 0.94))
        }
    }

    private func seenText(for drama: HGDrama) -> String? {
        guard let ep = library.lastEpisode(for: drama.seriesID), ep > 1 else { return nil }
        return "看到第 \(ep) 集"
    }

    private func open(_ drama: HGDrama) {
        Haptics.impact(.light, intensity: 0.5)
        playerRequest = PlayerRequest(seriesID: drama.seriesID, title: drama.title, cover: drama.cover, copyright: drama.copyright)
    }

    private func submit() {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        searchFocused = false
        Haptics.impact(.light, intensity: 0.5)
        Task { await runSearch(query: q, reset: true) }
    }

    private func runSearch(query q: String, reset: Bool) async {
        let target = q.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty else { return }
        if reset {
            submittedQuery = target
            loading = true
            errorMessage = nil
            results = []
            hasMore = false
            nextOffset = 0
        }
        do {
            let res = try await APIClient.shared.search(keyword: target, offset: reset ? 0 : nextOffset, limit: 30)
            if reset {
                results = res.items
            } else {
                let existing = Set(results.map(\.seriesID))
                results.append(contentsOf: res.items.filter { !existing.contains($0.seriesID) })
            }
            hasMore = res.hasMore && !res.items.isEmpty
            nextOffset = res.nextOffset ?? (results.count)
        } catch is CancellationError {
            return
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
        loading = false
        loadingMore = false
    }

    private func loadMore() async {
        guard hasMore, !loadingMore else { return }
        loadingMore = true
        await runSearch(query: submittedQuery, reset: false)
    }
}

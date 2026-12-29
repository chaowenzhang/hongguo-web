import SwiftUI

struct MineView: View {
    @Environment(SessionStore.self) private var session
    @Environment(UserLibraryStore.self) private var library
    @Environment(DownloadTasksStore.self) private var downloads
    let user: HGUser

    @State private var showFavorites = false
    @State private var showHistory = false
    @State private var showShare = false
    @State private var showDownloads = false
    @State private var showEmby = false
    @State private var showBatch = false
    @State private var playerRequest: PlayerRequest?
    @State private var showLogoutConfirm = false

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                profileCard
                statsRow
                menuGroup {
                    mineRow(icon: "star", title: "我的追剧", subtitle: "\(library.favorites.count) 部") { showFavorites = true }
                    Divider().overlay(Color.hgLine).padding(.leading, 58)
                    mineRow(icon: "clock.arrow.circlepath", title: "观看历史", subtitle: "\(library.history.count) 条") { showHistory = true }
                    Divider().overlay(Color.hgLine).padding(.leading, 58)
                    mineRow(icon: "square.and.arrow.up", title: "分享解析", subtitle: "粘贴红果分享链接") { showShare = true }
                    Divider().overlay(Color.hgLine).padding(.leading, 58)
                    mineRow(icon: "arrow.down.to.line", title: "下载任务", subtitle: downloads.entries.isEmpty ? "暂无任务" : "\(downloads.entries.count) 个任务") { showDownloads = true }
                }
                if session.isAdmin {
                    menuGroup {
                        mineRow(icon: "tv", title: "Emby 入库管理", subtitle: "队列 / 同步 / 已入库") { showEmby = true }
                        Divider().overlay(Color.hgLine).padding(.leading, 58)
                        mineRow(icon: "checkmark.square", title: "批量加入 Emby", subtitle: "从推荐榜多选入库") { showBatch = true }
                    }
                }
                menuGroup {
                    HStack(spacing: 12) {
                        Image(systemName: "server.rack")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(Color.hgBrand)
                            .frame(width: 36, height: 36)
                            .background(Color(hex: 0xFFF0EB), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                        VStack(alignment: .leading, spacing: 2) {
                            Text("服务器地址").font(.system(size: 14.5, weight: .semibold)).foregroundStyle(Color.hgText)
                            Text(APIClient.shared.baseURL.absoluteString).font(.system(size: 11.5)).foregroundStyle(Color.hgMuted).lineLimit(1)
                        }
                        Spacer()
                    }
                    .padding(.horizontal, 14).padding(.vertical, 12)
                    Divider().overlay(Color.hgLine).padding(.leading, 58)
                    Button {
                        showLogoutConfirm = true
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "rectangle.portrait.and.arrow.right")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(Color.hgError)
                                .frame(width: 36, height: 36)
                                .background(Color(hex: 0xFFEEED), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                            Text("退出登录").font(.system(size: 14.5, weight: .semibold)).foregroundStyle(Color.hgError)
                            Spacer()
                        }
                        .padding(.horizontal, 14).padding(.vertical, 12)
                    }
                    .buttonStyle(.plain)
                }
                Text("果壳剧场 · 仅供个人自用")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color.hgMuted)
                    .padding(.top, 4)
                    .padding(.bottom, 104)
            }
            .padding(.horizontal, 14)
            .padding(.top, 8)
        }
        .background(Color.hgBg.ignoresSafeArea())
        .sheet(isPresented: $showFavorites) {
            LibraryListView(kind: .favorites) { play($0) }
        }
        .sheet(isPresented: $showHistory) {
            LibraryListView(kind: .history) { play($0) }
        }
        .sheet(isPresented: $showShare) {
            ShareResolveSheet { req in
                showShare = false
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    playerRequest = req
                }
            }
        }
        .sheet(isPresented: $showDownloads) {
            DownloadsView()
        }
        .sheet(isPresented: $showEmby) {
            EmbyManagementView()
        }
        .sheet(isPresented: $showBatch) {
            BatchEmbyView()
        }
        .fullScreenCover(item: $playerRequest) { req in
            PlayerHostView(request: req)
        }
        .confirmationDialog("确定退出登录吗？", isPresented: $showLogoutConfirm, titleVisibility: .visible) {
            Button("退出登录", role: .destructive) {
                Task { await session.logout() }
            }
            Button("取消", role: .cancel) {}
        }
    }

    private var profileCard: some View {
        HStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(Color.hgBrandGradient)
                    .frame(width: 64, height: 64)
                    .shadow(color: Color.hgBrand.opacity(0.3), radius: 12, x: 0, y: 7)
                Text(String(user.username.prefix(1)).uppercased())
                    .font(.system(size: 26, weight: .heavy, design: .rounded))
                    .foregroundStyle(.white)
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(user.username).font(.system(size: 20, weight: .heavy, design: .rounded)).foregroundStyle(Color.hgText)
                    Text(user.isAdmin ? "管理员" : "普通用户")
                        .font(.system(size: 10.5, weight: .heavy))
                        .foregroundStyle(Color.hgBrandDeep)
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(Color(hex: 0xFFF0EB), in: Capsule())
                }
                Text("果壳剧场 · 你的私人短剧剧场")
                    .font(.system(size: 12)).foregroundStyle(Color.hgMuted)
            }
            Spacer(minLength: 0)
        }
        .padding(16)
        .background(
            LinearGradient(colors: [Color.white, Color(hex: 0xFFF3ED)], startPoint: .topLeading, endPoint: .bottomTrailing),
            in: RoundedRectangle(cornerRadius: 22, style: .continuous)
        )
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(Color.hgLine, lineWidth: 1))
        .shadow(color: Color(hex: 0x9A4632).opacity(0.08), radius: 14, x: 0, y: 6)
    }

    private var statsRow: some View {
        HStack(spacing: 10) {
            statButton(value: "\(library.favorites.count)", label: "我的追剧", icon: nil) { showFavorites = true }
            statButton(value: "\(library.history.count)", label: "观看历史", icon: nil) { showHistory = true }
            statButton(value: "", label: "下载任务", icon: "arrow.down.to.line") { showDownloads = true }
        }
    }

    private func statButton(value: String, label: String, icon: String?, action: @escaping () -> Void) -> some View {
        Button(action: {
            Haptics.impact(.light, intensity: 0.5)
            action()
        }) label: {
            VStack(spacing: 4) {
                if let icon {
                    Image(systemName: icon)
                        .font(.system(size: 20, weight: .bold))
                        .foregroundStyle(Color.hgBrand)
                        .frame(height: 25)
                } else {
                    Text(value)
                        .font(.system(size: 21, weight: .heavy, design: .rounded))
                        .foregroundStyle(Color.hgBrand)
                        .frame(height: 25)
                }
                Text(label).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Color.hgTextDim)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .background(Color.hgSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color.hgLine, lineWidth: 1))
            .shadow(color: Color(hex: 0x9A4632).opacity(0.06), radius: 10, x: 0, y: 4)
        }
        .buttonStyle(PressableButtonStyle(scale: 0.96))
    }

    private func menuGroup<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(spacing: 0) { content() }
            .background(Color.hgSurface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Color.hgLine, lineWidth: 1))
            .shadow(color: Color(hex: 0x9A4632).opacity(0.06), radius: 12, x: 0, y: 5)
    }

    private func mineRow(icon: String, title: String, subtitle: String? = nil, action: @escaping () -> Void) -> some View {
        Button(action: {
            Haptics.impact(.light, intensity: 0.4)
            action()
        }) label: {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Color.hgBrand)
                    .frame(width: 36, height: 36)
                    .background(
                        LinearGradient(colors: [Color(hex: 0xFFF2EC), Color(hex: 0xFFE7DC)], startPoint: .topLeading, endPoint: .bottomTrailing),
                        in: RoundedRectangle(cornerRadius: 11, style: .continuous)
                    )
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.system(size: 14.5, weight: .semibold)).foregroundStyle(Color.hgText)
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle).font(.system(size: 11.5)).foregroundStyle(Color.hgMuted)
                    }
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(Color.hgMuted.opacity(0.8))
            }
            .padding(.horizontal, 14).padding(.vertical, 11)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func play(_ item: UserLibraryItem) {
        showFavorites = false
        showHistory = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            playerRequest = PlayerRequest(seriesID: item.sid, title: item.title, cover: item.cover, copyright: item.copyright, startEpisode: item.ep > 0 ? item.ep : nil)
        }
    }
}

enum LibraryListKind { case favorites, history }

struct LibraryListView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(UserLibraryStore.self) private var library
    let kind: LibraryListKind
    let onPlay: (UserLibraryItem) -> Void

    private var items: [UserLibraryItem] {
        kind == .favorites ? library.favorites : library.history
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Color.hgBg.ignoresSafeArea()
                if items.isEmpty {
                    VStack {
                        Spacer()
                        HGEmptyState(
                            icon: kind == .favorites ? "star" : "clock.arrow.circlepath",
                            title: kind == .favorites ? "还没有追剧" : "还没有播放记录",
                            subtitle: kind == .favorites ? "在首页或详情页点「追剧」即可收藏" : "播放过的短剧会自动记录在这里"
                        )
                        Spacer()
                    }
                } else {
                    ScrollView {
                        VStack(spacing: 10) {
                            ForEach(items) { item in
                                HStack(spacing: 12) {
                                    Button {
                                        onPlay(item)
                                    } label: {
                                        HStack(spacing: 12) {
                                            HGCover(urlString: item.cover)
                                                .frame(width: 58, height: 78)
                                                .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                                            VStack(alignment: .leading, spacing: 4) {
                                                Text(item.title).font(.system(size: 14.5, weight: .bold)).foregroundStyle(Color.hgText).lineLimit(2)
                                                if item.ep > 0 {
                                                    Text(item.total > 0 ? "看到第 \(item.ep) 集 / 共 \(item.total) 集" : "看到第 \(item.ep) 集")
                                                        .font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.hgBrand)
                                                }
                                                if !item.copyright.isEmpty {
                                                    Text(item.copyright).font(.system(size: 11.5)).foregroundStyle(Color.hgMuted).lineLimit(1)
                                                }
                                            }
                                            Spacer()
                                            Image(systemName: "play.circle.fill").font(.system(size: 24)).foregroundStyle(Color.hgBrand)
                                        }
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    Button {
                                        if kind == .favorites { library.removeFavorite(item.sid) }
                                    } label: {
                                        Image(systemName: "trash")
                                            .font(.system(size: 13, weight: .semibold))
                                            .foregroundStyle(kind == .favorites ? Color.hgMuted : Color.clear)
                                            .frame(width: 32, height: 32)
                                    }
                                    .buttonStyle(.plain)
                                    .disabled(kind != .favorites)
                                }
                                .padding(10)
                                .hgCard(radius: 17, padding: 0)
                            }
                            if kind == .history {
                                Button("清空播放历史") {
                                    library.clearHistory()
                                    Haptics.notify(.success)
                                }
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(Color.hgMuted)
                                .padding(.top, 4)
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.top, 8)
                        .padding(.bottom, 24)
                    }
                }
            }
            .navigationTitle(kind == .favorites ? "我的追剧" : "观看历史")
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
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }
}

struct ShareResolveSheet: View {
    @Environment(\.dismiss) private var dismiss
    let onResolved: (PlayerRequest) -> Void
    @State private var text = ""
    @State private var busy = false
    @State private var errorMessage = ""

    var body: some View {
        NavigationStack {
            ZStack {
                Color.hgBg.ignoresSafeArea()
                VStack(alignment: .leading, spacing: 14) {
                    Text("粘贴「红果短剧 App」复制的分享消息或链接，识别后自动打开对应剧集。")
                        .font(.system(size: 13.5)).foregroundStyle(Color.hgTextDim)
                    TextEditor(text: $text)
                        .font(.system(size: 14.5))
                        .scrollContentBackground(.hidden)
                        .padding(10)
                        .frame(minHeight: 140)
                        .background(Color.hgSurface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.hgLine, lineWidth: 1))
                    if !errorMessage.isEmpty {
                        Text(errorMessage).font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.hgError)
                    }
                    HStack(spacing: 10) {
                        Button {
                            if let s = UIPasteboard.general.string, !s.isEmpty {
                                text = s
                            } else {
                                errorMessage = "剪贴板里没有文本"
                            }
                        } label: {
                            Label("粘贴", systemImage: "doc.on.clipboard")
                                .font(.system(size: 13.5, weight: .bold)).foregroundStyle(Color.hgTextDim)
                                .frame(maxWidth: .infinity).frame(height: 44)
                                .background(Color.hgSurface, in: Capsule())
                                .overlay(Capsule().strokeBorder(Color.hgLine, lineWidth: 1))
                        }
                        .buttonStyle(PressableButtonStyle(scale: 0.97))
                        Button {
                            Task { await resolve() }
                        } label: {
                            HStack(spacing: 6) {
                                if busy { ProgressView().tint(.white) }
                                Text(busy ? "解析中…" : "解析并播放").font(.system(size: 13.5, weight: .bold))
                            }
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity).frame(height: 44)
                            .background(Color.hgBrandGradient, in: Capsule())
                        }
                        .buttonStyle(PressableButtonStyle(scale: 0.97))
                        .disabled(busy)
                    }
                    Spacer()
                }
                .padding(16)
            }
            .navigationTitle("分享解析")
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
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func resolve() async {
        let raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { errorMessage = "请先粘贴分享文案或链接"; return }
        busy = true
        errorMessage = ""
        do {
            let r = try await APIClient.shared.resolveShare(text: raw)
            guard !r.seriesID.isEmpty else { errorMessage = "未识别到剧集"; busy = false; return }
            let req = PlayerRequest(seriesID: r.seriesID, title: r.title, cover: r.cover, copyright: r.copyright, startEpisode: r.episode?.index)
            Haptics.notify(.success)
            onResolved(req)
        } catch {
            errorMessage = "解析失败：" + ((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            Haptics.notify(.error)
        }
        busy = false
    }
}

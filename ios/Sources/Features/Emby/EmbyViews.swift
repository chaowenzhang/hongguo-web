import SwiftUI

struct EmbyManagementView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var status: HGEmbyStatus?
    @State private var loading = true
    @State private var errorMessage: String?
    @State private var toastText: String?
    @State private var acting = false
    @State private var pendingRemove: HGEmbyLibraryEntry?

    var body: some View {
        NavigationStack {
            ZStack {
                Color.hgBg.ignoresSafeArea()
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        if loading && status == nil {
                            ProgressView().tint(Color.hgBrand).frame(maxWidth: .infinity).padding(.top, 60)
                        } else if let errorMessage, status == nil {
                            HGErrorBanner(message: errorMessage, retry: { Task { await refresh(showLoading: true) } })
                                .padding(.top, 30)
                        } else if let status {
                            statsGrid(status)
                            actionRow(status)
                            if let active = status.activeTask {
                                activeTaskCard(active)
                            }
                            if !status.queuedTasks.isEmpty {
                                queueCard(status.queuedTasks)
                            }
                            tasksSection(status.tasks)
                            trackedSection(status.tracked)
                            if !status.recentPlayErrors.isEmpty {
                                errorsSection(status.recentPlayErrors)
                            }
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.bottom, 28)
                }
            }
            .navigationTitle("Emby 入库管理")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        Task { await refresh(showLoading: false) }
                    } label: {
                        Image(systemName: "arrow.clockwise").font(.system(size: 14, weight: .bold)).foregroundStyle(Color.hgTextDim)
                    }
                }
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
                if let toastText {
                    HGToastView(text: toastText).padding(.bottom, 24).transition(.opacity)
                }
            }
            .animation(.easeInOut(duration: 0.2), value: toastText)
            .task {
                await refresh(showLoading: true)
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 3_000_000_000)
                    if !acting { await refresh(showLoading: false) }
                }
            }
            .confirmationDialog(
                "移除《\(pendingRemove?.title ?? "")》",
                isPresented: Binding(get: { pendingRemove != nil }, set: { if !$0 { pendingRemove = nil } }),
                titleVisibility: .visible
            ) {
                if let item = pendingRemove {
                    Button("移除记录（保留库文件）") { Task { await remove(item, deleteFiles: false) } }
                    Button("移除并删除库文件", role: .destructive) { Task { await remove(item, deleteFiles: true) } }
                }
                Button("取消", role: .cancel) { pendingRemove = nil }
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }

    private func statsGrid(_ s: HGEmbyStatus) -> some View {
        let cols = Array(repeating: GridItem(.flexible(), spacing: 10), count: 2)
        return LazyVGrid(columns: cols, spacing: 10) {
            statCard("已入库剧集", "\(s.tracked.count)", "\(s.tracked.reduce(0) { $0 + $1.episodeCount }) 集", icon: "tv")
            statCard("同步队列", "\((s.activeTask != nil ? 1 : 0) + s.queuedCount)", s.activeTask == nil ? "空闲" : "正在同步", icon: "arrow.triangle.2.circlepath")
        }
    }

    private func statCard(_ title: String, _ value: String, _ sub: String, icon: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: icon).font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.hgBrand)
                Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.hgMuted)
            }
            Text(value).font(.system(size: 24, weight: .heavy, design: .rounded)).foregroundStyle(Color.hgBrand)
            Text(sub).font(.system(size: 11.5)).foregroundStyle(Color.hgMuted).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(13)
        .background(Color.hgSurface, in: RoundedRectangle(cornerRadius: 17, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 17, style: .continuous).strokeBorder(Color.hgLine, lineWidth: 1))
        .shadow(color: Color(hex: 0x9A4632).opacity(0.06), radius: 10, x: 0, y: 4)
    }

    private func actionRow(_ s: HGEmbyStatus) -> some View {
        HStack(spacing: 10) {
            Button {
                Task { await syncAll(force: false) }
            } label: {
                Label("检查更新", systemImage: "arrow.clockwise")
                    .font(.system(size: 13.5, weight: .bold))
                    .foregroundStyle(Color.hgTextDim)
                    .frame(maxWidth: .infinity).frame(height: 42)
                    .background(Color.hgSurface, in: Capsule())
                    .overlay(Capsule().strokeBorder(Color.hgLine, lineWidth: 1))
            }
            .buttonStyle(PressableButtonStyle(scale: 0.97))
            .disabled(acting)

            Button {
                Task { await syncAll(force: true) }
            } label: {
                Label(acting ? "提交中…" : "全部强制同步", systemImage: "arrow.triangle.2.circlepath")
                    .font(.system(size: 13.5, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity).frame(height: 42)
                    .background(Color.hgBrandGradient, in: Capsule())
            }
            .buttonStyle(PressableButtonStyle(scale: 0.97))
            .disabled(acting)
        }
    }

    private func activeTaskCard(_ task: HGEmbyTask) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(task.title.isEmpty ? (task.type == "sync_all" ? "全部同步" : "整剧入库") : task.title)
                    .font(.system(size: 14.5, weight: .bold)).foregroundStyle(Color.hgText).lineLimit(1)
                Spacer()
                Text(task.status == "running" ? "进行中" : "排队中")
                    .font(.system(size: 11, weight: .bold)).foregroundStyle(Color.hgBrand)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Color(hex: 0xFFF0EB), in: Capsule())
            }
            if !task.message.isEmpty {
                Text(task.message).font(.system(size: 12.5)).foregroundStyle(Color.hgTextDim).lineLimit(2)
            }
            ProgressView(value: taskProgress(task)).tint(Color.hgBrand)
            Text(taskProgressText(task)).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Color.hgMuted)
        }
        .padding(14)
        .background(
            LinearGradient(colors: [Color(hex: 0xFFF4EE), Color.hgSurface], startPoint: .topLeading, endPoint: .bottomTrailing),
            in: RoundedRectangle(cornerRadius: 18, style: .continuous)
        )
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color.hgBrand.opacity(0.18), lineWidth: 1))
    }

    private func queueCard(_ tasks: [HGEmbyTask]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("等待队列（\(tasks.count)）").font(.system(size: 13.5, weight: .bold)).foregroundStyle(Color.hgText)
            ForEach(tasks) { task in
                HStack(spacing: 8) {
                    Image(systemName: "clock").font(.system(size: 12)).foregroundStyle(Color.hgMuted)
                    Text(task.title.isEmpty ? task.seriesID : task.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.hgTextDim).lineLimit(1)
                    Spacer()
                    Text("排队中").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Color.hgMuted)
                }
            }
        }
        .padding(14)
        .hgCard(radius: 18, padding: 0)
    }

    @ViewBuilder
    private func tasksSection(_ tasks: [HGEmbyTask]) -> some View {
        if !tasks.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                HGSectionHeader(title: "最近任务", trailing: "\(tasks.count) 条")
                VStack(spacing: 10) {
                    ForEach(tasks.prefix(12)) { task in
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: task.isFailed ? "exclamationmark.triangle.fill" : (task.isActive ? "arrow.triangle.2.circlepath" : "checkmark.circle.fill"))
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(task.isFailed ? Color.hgError : (task.isActive ? Color.hgBrand : Color(hex: 0x1F9D68)))
                                .padding(.top, 2)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(task.title.isEmpty ? (task.type == "sync_all" ? "全部同步" : task.seriesID) : task.title)
                                    .font(.system(size: 13.5, weight: .bold)).foregroundStyle(Color.hgText).lineLimit(1)
                                Text(task.error.isEmpty ? (task.message.isEmpty ? task.status : task.message) : task.error)
                                    .font(.system(size: 12)).foregroundStyle(task.isFailed ? Color.hgError : Color.hgMuted).lineLimit(2)
                                Text("\(task.type) · \(task.status) · \(task.updatedAt.prefix(19).replacingOccurrences(of: "T", with: " "))")
                                    .font(.system(size: 10.5)).foregroundStyle(Color.hgMuted.opacity(0.85))
                            }
                            Spacer(minLength: 6)
                            if task.isFailed {
                                Button("重试") { Task { await retry(task) } }
                                    .font(.system(size: 12, weight: .bold)).foregroundStyle(.white)
                                    .padding(.horizontal, 12).padding(.vertical, 6)
                                    .background(Color.hgBrandGradient, in: Capsule())
                                    .buttonStyle(.plain)
                                    .disabled(acting)
                            }
                        }
                        .padding(12)
                        .background(Color.hgSurface, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 15, style: .continuous).strokeBorder(Color.hgLine, lineWidth: 1))
                    }
                }
            }
        }
    }

    private func trackedSection(_ tracked: [HGEmbyLibraryEntry]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HGSectionHeader(title: "已入库短剧", trailing: "\(tracked.count) 部")
            if tracked.isEmpty {
                HGEmptyState(icon: "tv", title: "还没有已入库的短剧", subtitle: "在播放页或首页点「加入 Emby」，或使用「批量入库」")
            } else {
                VStack(spacing: 10) {
                    ForEach(tracked, id: \.seriesID) { item in
                        HStack(spacing: 12) {
                            HGCover(urlString: item.cover)
                                .frame(width: 52, height: 68)
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            VStack(alignment: .leading, spacing: 4) {
                                Text(item.title.isEmpty ? item.seriesID : item.title)
                                    .font(.system(size: 14, weight: .bold)).foregroundStyle(Color.hgText).lineLimit(1)
                                Text("\(item.episodeCount) 集 · \(item.folder)").font(.system(size: 11.5)).foregroundStyle(Color.hgMuted).lineLimit(1)
                                if !item.lastError.isEmpty {
                                    Text(item.lastError).font(.system(size: 11)).foregroundStyle(Color.hgError).lineLimit(1)
                                }
                            }
                            Spacer(minLength: 4)
                            Menu {
                                Button {
                                    Task { await syncOne(item) }
                                } label: { Label("重新同步", systemImage: "arrow.clockwise") }
                                Button(role: .destructive) {
                                    pendingRemove = item
                                } label: { Label("移除", systemImage: "trash") }
                            } label: {
                                Image(systemName: "ellipsis")
                                    .font(.system(size: 14, weight: .bold))
                                    .foregroundStyle(Color.hgTextDim)
                                    .frame(width: 32, height: 32)
                                    .background(Color.hgSurfaceSoft, in: Circle())
                            }
                        }
                        .padding(10)
                        .background(Color.hgSurface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.hgLine, lineWidth: 1))
                    }
                }
            }
        }
    }

    private func errorsSection(_ errors: [HGEmbyPlayError]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HGSectionHeader(title: "最近播放失败", trailing: "\(errors.count) 条")
            VStack(alignment: .leading, spacing: 6) {
                ForEach(0..<min(errors.count, 6), id: \.self) { i in
                    let err = errors[i]
                    Text("\(err.vid) · \(err.code.isEmpty ? "HTTP \(err.status)" : err.code)：\(err.detail)")
                        .font(.system(size: 11.5)).foregroundStyle(Color.hgTextDim).lineLimit(2)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.hgSurface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.hgLine, lineWidth: 1))
        }
    }

    private func taskProgress(_ task: HGEmbyTask) -> Double {
        let p = task.progress
        if p.episodesTotal > 0 { return min(1, Double(p.episodesDone) / Double(p.episodesTotal)) }
        if p.seasonsTotal > 0 { return min(1, Double(p.seasonsDone) / Double(p.seasonsTotal)) }
        if p.total > 0 { return min(1, Double(p.done) / Double(p.total)) }
        return task.status == "done" ? 1 : 0
    }

    private func taskProgressText(_ task: HGEmbyTask) -> String {
        let p = task.progress
        if p.episodesTotal > 0 { return "剧集 \(p.episodesDone)/\(p.episodesTotal) · 写入 \(p.written) 个文件" }
        if p.seasonsTotal > 0 { return "季 \(p.seasonsDone)/\(p.seasonsTotal) · 已写入 \(p.written)" }
        return p.done > 0 ? "\(p.done)/\(p.total)" : "准备中…"
    }

    private func refresh(showLoading: Bool) async {
        if showLoading { loading = true }
        do {
            status = try await APIClient.shared.fetchEmbyStatus(seriesID: nil)
            errorMessage = nil
        } catch is CancellationError {
            return
        } catch {
            if status == nil { errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription }
        }
        loading = false
    }

    private func syncAll(force: Bool) async {
        guard !acting else { return }
        acting = true
        do {
            _ = try await APIClient.shared.embySyncAll(force: force)
            showToast(force ? "已提交全部强制同步" : "已提交检查更新")
            await refresh(showLoading: false)
        } catch {
            showToast("操作失败：" + ((error as? LocalizedError)?.errorDescription ?? error.localizedDescription))
        }
        acting = false
    }

    private func syncOne(_ item: HGEmbyLibraryEntry) async {
        guard !acting else { return }
        acting = true
        do {
            _ = try await APIClient.shared.embySync(seriesID: item.seriesID)
            showToast("已提交同步：\(item.title)")
            await refresh(showLoading: false)
        } catch {
            showToast("同步失败：" + ((error as? LocalizedError)?.errorDescription ?? error.localizedDescription))
        }
        acting = false
    }

    private func remove(_ item: HGEmbyLibraryEntry, deleteFiles: Bool) async {
        pendingRemove = nil
        guard !acting else { return }
        acting = true
        do {
            _ = try await APIClient.shared.removeEmbySeries(seriesID: item.seriesID, deleteFiles: deleteFiles)
            showToast(deleteFiles ? "已移除并删除库文件" : "已移除记录")
            await refresh(showLoading: false)
        } catch {
            showToast("移除失败：" + ((error as? LocalizedError)?.errorDescription ?? error.localizedDescription))
        }
        acting = false
    }

    private func retry(_ task: HGEmbyTask) async {
        guard !acting else { return }
        acting = true
        do {
            _ = try await APIClient.shared.retryEmbyTask(id: task.id)
            showToast("已重试任务")
            await refresh(showLoading: false)
        } catch {
            showToast("重试失败：" + ((error as? LocalizedError)?.errorDescription ?? error.localizedDescription))
        }
        acting = false
    }

    private func showToast(_ text: String) {
        toastText = text
        Task {
            try? await Task.sleep(nanoseconds: 2_200_000_000)
            if toastText == text { toastText = nil }
        }
    }
}

struct BatchEmbyView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var items: [HGDrama] = []
    @State private var selected: Set<String> = []
    @State private var loading = true
    @State private var busy = false
    @State private var errorMessage: String?
    @State private var toastText: String?

    private let cols = Array(repeating: GridItem(.flexible(), spacing: 10, alignment: .top), count: 3)

    var body: some View {
        NavigationStack {
            ZStack {
                Color.hgBg.ignoresSafeArea()
                if loading {
                    HGSkeletonGrid(count: 9)
                } else if let errorMessage {
                    VStack {
                        Spacer()
                        HGErrorBanner(message: errorMessage, retry: { Task { await load() } })
                        Spacer()
                    }
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            HStack {
                                Text("已选 \(selected.count) 部").font(.system(size: 13.5, weight: .bold)).foregroundStyle(Color.hgText)
                                Spacer()
                                Button(selected.count == items.count ? "清空" : "全选") {
                                    Haptics.selection()
                                    if selected.count == items.count { selected.removeAll() }
                                    else { selected = Set(items.map(\.seriesID)) }
                                }
                                .font(.system(size: 13, weight: .bold)).foregroundStyle(Color.hgBrand)
                            }
                            .padding(.horizontal, 4)
                            LazyVGrid(columns: cols, spacing: 16) {
                                ForEach(items) { drama in
                                    let isOn = selected.contains(drama.seriesID)
                                    HGPosterCard(
                                        title: drama.title,
                                        cover: drama.cover,
                                        badge: drama.tags.first,
                                        episodeCount: drama.episodeCount,
                                        subtitle: drama.copyright,
                                        selected: isOn,
                                        batchMode: true
                                    ) {
                                        Haptics.selection()
                                        if isOn { selected.remove(drama.seriesID) } else { selected.insert(drama.seriesID) }
                                    }
                                }
                            }
                            HGPrimaryButton(title: "加入 Emby（\(selected.count) 部）", systemImage: "tv", loading: busy) {
                                Task { await submit() }
                            }
                            .disabled(selected.isEmpty)
                            .opacity(selected.isEmpty ? 0.5 : 1)
                            .padding(.top, 4)
                        }
                        .padding(.horizontal, 12)
                        .padding(.bottom, 26)
                    }
                }
            }
            .navigationTitle("批量加入 Emby")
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
                if let toastText { HGToastView(text: toastText).padding(.bottom, 24) }
            }
            .task { await load() }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }

    private func load() async {
        loading = true
        errorMessage = nil
        do {
            let page = try await APIClient.shared.fetchRank(board: .recommend, limit: 30)
            items = page.items
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
        loading = false
    }

    private func submit() async {
        guard !busy, !selected.isEmpty else { return }
        busy = true
        let chosen = items.filter { selected.contains($0.seriesID) }
        let titles = Dictionary(uniqueKeysWithValues: chosen.map { ($0.seriesID, $0.title) })
        do {
            let r = try await APIClient.shared.embyImport(ids: chosen.map(\.seriesID), titles: titles)
            toastText = r.skipped == true ? "所选项均已入库" : "已提交 \(chosen.count) 部整剧入库任务"
            Haptics.notify(.success)
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            dismiss()
        } catch {
            toastText = "提交失败：" + ((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            Haptics.notify(.error)
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            toastText = nil
        }
        busy = false
    }
}

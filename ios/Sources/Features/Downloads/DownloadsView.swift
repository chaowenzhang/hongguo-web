import SwiftUI

struct DownloadsView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(DownloadTasksStore.self) private var downloads
    @State private var tasks: [String: HGDownloadTask] = [:]
    @State private var errors: [String: String] = [:]
    @State private var busyIDs: Set<String> = []
    @State private var toastText: String?

    var body: some View {
        NavigationStack {
            ZStack {
                Color.hgBg.ignoresSafeArea()
                if downloads.entries.isEmpty {
                    VStack {
                        Spacer()
                        HGEmptyState(icon: "arrow.down.to.line", title: "还没有下载任务", subtitle: "在短剧详情页点击「下载本剧」即可在服务端后台下载")
                        Spacer()
                    }
                } else {
                    ScrollView {
                        VStack(spacing: 12) {
                            ForEach(downloads.entries) { entry in
                                taskCard(entry)
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.top, 8)
                        .padding(.bottom, 26)
                    }
                }
            }
            .navigationTitle("下载任务")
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
            .task {
                await refresh()
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 2_500_000_000)
                    if Task.isCancelled { break }
                    await refresh()
                }
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }

    private func taskCard(_ entry: DownloadTasksStore.Entry) -> some View {
        let task = tasks[entry.id]
        let error = errors[entry.id]
        return VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(task?.title.isEmpty == false ? task!.title : (entry.title.isEmpty ? entry.seriesId : entry.title))
                        .font(.system(size: 14.5, weight: .bold)).foregroundStyle(Color.hgText).lineLimit(1)
                    Text(entry.rangeText).font(.system(size: 12)).foregroundStyle(Color.hgMuted)
                }
                Spacer()
                statusPill(task, error)
            }
            if let task {
                ProgressView(value: task.progress).tint(Color.hgBrand)
                HStack {
                    Text("\(task.done)/\(task.total) 集").font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.hgTextDim)
                    Spacer()
                    if !task.failed.isEmpty {
                        Text("失败 \(task.failed.count) 集").font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.hgError)
                    }
                }
                if !task.failed.isEmpty {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(0..<min(task.failed.count, 3), id: \.self) { i in
                            let f = task.failed[i]
                            Text("第 \(f.index) 集：\(f.error)").font(.system(size: 11.5)).foregroundStyle(Color.hgError).lineLimit(1)
                        }
                        if task.failed.count > 3 {
                            Text("… 另有 \(task.failed.count - 3) 集失败").font(.system(size: 11)).foregroundStyle(Color.hgMuted)
                        }
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(hex: 0xFFF0EF), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                if let error {
                    Text(error).font(.system(size: 12)).foregroundStyle(Color.hgError)
                }
                if !task.dir.isEmpty && task.status == "done" {
                    Text("保存位置：\(task.dir)").font(.system(size: 11.5)).foregroundStyle(Color.hgMuted).lineLimit(2)
                }
                HStack(spacing: 8) {
                    if !task.failed.isEmpty && task.status != "running" {
                        Button {
                            Task { await retry(entry) }
                        } label: {
                            Label("重试失败", systemImage: "arrow.clockwise")
                                .font(.system(size: 12.5, weight: .bold)).foregroundStyle(.white)
                                .padding(.horizontal, 14).frame(height: 34)
                                .background(Color.hgBrandGradient, in: Capsule())
                        }
                        .buttonStyle(PressableButtonStyle(scale: 0.95))
                        .disabled(busyIDs.contains(entry.id))
                    }
                    Spacer()
                    Button {
                        downloads.remove(entry.id)
                        tasks[entry.id] = nil
                        errors[entry.id] = nil
                    } label: {
                        Text("移除记录").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Color.hgMuted)
                    }
                    .buttonStyle(.plain)
                }
            } else {
                HStack(spacing: 8) {
                    ProgressView().tint(Color.hgBrand)
                    Text("正在查询任务状态…").font(.system(size: 12.5)).foregroundStyle(Color.hgMuted)
                }
            }
        }
        .padding(14)
        .hgCard(radius: 18, padding: 0)
    }

    @ViewBuilder
    private func statusPill(_ task: HGDownloadTask?, _ error: String?) -> some View {
        if let task {
            let (text, color): (String, Color) = {
                switch task.status {
                case "running": return ("下载中", Color.hgBrand)
                case "done": return ("已完成", Color(hex: 0x1F9D68))
                case "failed": return ("失败", Color.hgError)
                default: return (task.status.isEmpty ? "未知" : task.status, Color.hgMuted)
                }
            }()
            Text(text).font(.system(size: 11.5, weight: .bold)).foregroundStyle(color)
                .padding(.horizontal, 9).padding(.vertical, 4)
                .background(color.opacity(0.12), in: Capsule())
        } else if error != nil {
            Text("已失效").font(.system(size: 11.5, weight: .bold)).foregroundStyle(Color.hgMuted)
                .padding(.horizontal, 9).padding(.vertical, 4)
                .background(Color.hgSurfaceSoft, in: Capsule())
        } else {
            ProgressView().scaleEffect(0.7)
        }
    }

    private func refresh() async {
        for entry in downloads.entries {
            do {
                let t = try await APIClient.shared.fetchDownloadTask(id: entry.id)
                tasks[entry.id] = t
                errors[entry.id] = nil
            } catch {
                errors[entry.id] = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
        }
    }

    private func retry(_ entry: DownloadTasksStore.Entry) async {
        guard !busyIDs.contains(entry.id) else { return }
        busyIDs.insert(entry.id)
        do {
            let t = try await APIClient.shared.retryDownloadTask(id: entry.id)
            tasks[entry.id] = t
            errors[entry.id] = nil
            Haptics.notify(.success)
        } catch {
            toastText = "重试失败：" + ((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            toastText = nil
        }
        busyIDs.remove(entry.id)
    }
}

import CryptoKit
import Foundation
import OSLog

private let episodeCacheLog = Logger(subsystem: "com.chaowenzhang.hongguo", category: "FeedPreview")

struct FeedEpisodeCacheFile: Codable {
    static let currentSchemaVersion = 1

    var schemaVersion: Int
    var baseURL: String
    var userID: String
    var updatedAt: Date
    var entries: [String: HGEpisodesResponse]
}

/// 首页预览的 /episodes 结果缓存（内存 LRU + 磁盘 JSON，按 baseURL + userID 隔离）。
/// 与 HomeFeedCache 共用目录，退出登录 clearAll 时一并清理；只缓存展示/取流所需剧集数据，不含凭据。
final class FeedEpisodeCache {
    static let shared = FeedEpisodeCache()

    private let maxEntries = 80
    private let ioQueue = DispatchQueue(label: "com.chaowenzhang.hongguo.episodecache", qos: .utility)
    private var writeGeneration = 0
    private var pendingFile: FeedEpisodeCacheFile?
    private var pendingScope: (baseURL: URL, userID: String)?

    private var entries: [String: HGEpisodesResponse] = [:]
    private var recency: [String] = []
    private var loadedScope: String?
    private var lastScope: (baseURL: URL, userID: String)?

    private init() {}

    private func directoryURL() -> URL? {
        guard let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }
        return base
            .appendingPathComponent("GuokeTheater", isDirectory: true)
            .appendingPathComponent("HomeFeedCache", isDirectory: true)
    }

    private func scopeKey(baseURL: URL, userID: String) -> String {
        baseURL.absoluteString + "|" + userID
    }

    private func fileURL(baseURL: URL, userID: String) -> URL? {
        let scope = "episodes|" + scopeKey(baseURL: baseURL, userID: userID)
        let digest = SHA256.hash(data: Data(scope.utf8))
        let hex = digest.map { String(format: "%02x", Int($0)) }.joined()
        return directoryURL()?.appendingPathComponent(String(hex.prefix(32)) + ".json")
    }

    private func ensureLoaded(baseURL: URL, userID: String) {
        let scope = scopeKey(baseURL: baseURL, userID: userID)
        guard loadedScope != scope else { return }
        loadedScope = scope
        lastScope = (baseURL, userID)
        entries.removeAll()
        recency.removeAll()
        guard let url = fileURL(baseURL: baseURL, userID: userID),
              let data = try? Data(contentsOf: url) else { return }
        let decoder = JSONDecoder()
        guard let file = try? decoder.decode(FeedEpisodeCacheFile.self, from: data),
              file.schemaVersion == FeedEpisodeCacheFile.currentSchemaVersion,
              file.baseURL == baseURL.absoluteString,
              file.userID == userID else { return }
        entries = file.entries
        recency = Array(file.entries.keys)
        episodeCacheLog.info("episode cache loaded entries=\(file.entries.count)")
    }

    func response(seriesID: String, baseURL: URL, userID: String) -> HGEpisodesResponse? {
        ensureLoaded(baseURL: baseURL, userID: userID)
        guard let hit = entries[seriesID] else { return nil }
        recency.removeAll { $0 == seriesID }
        recency.append(seriesID)
        return hit
    }

    func store(_ response: HGEpisodesResponse, seriesID: String, baseURL: URL, userID: String) {
        ensureLoaded(baseURL: baseURL, userID: userID)
        entries[seriesID] = response
        recency.removeAll { $0 == seriesID }
        recency.append(seriesID)
        while recency.count > maxEntries, let oldest = recency.first {
            recency.removeFirst()
            entries.removeValue(forKey: oldest)
        }
        scheduleSave(baseURL: baseURL, userID: userID)
    }

    private func scheduleSave(baseURL: URL, userID: String) {
        let file = FeedEpisodeCacheFile(
            schemaVersion: FeedEpisodeCacheFile.currentSchemaVersion,
            baseURL: baseURL.absoluteString,
            userID: userID,
            updatedAt: Date(),
            entries: entries
        )
        pendingFile = file
        pendingScope = (baseURL, userID)
        writeGeneration += 1
        let gen = writeGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            guard let self, self.writeGeneration == gen else { return }
            let snapshot = self.pendingFile
            let scope = self.pendingScope
            self.pendingFile = nil
            self.pendingScope = nil
            guard let snapshot, let scope else { return }
            self.ioQueue.async { [weak self] in
                self?.write(snapshot, baseURL: scope.baseURL, userID: scope.userID)
            }
        }
    }

    func flush() {
        writeGeneration += 1
        guard let file = pendingFile, let scope = pendingScope else {
            pendingFile = nil
            pendingScope = nil
            return
        }
        pendingFile = nil
        pendingScope = nil
        ioQueue.async { [weak self] in
            self?.write(file, baseURL: scope.baseURL, userID: scope.userID)
        }
    }

    func clearAll() {
        writeGeneration += 1
        pendingFile = nil
        pendingScope = nil
        entries.removeAll()
        recency.removeAll()
        loadedScope = nil
        let scope = lastScope
        lastScope = nil
        // 同一 ioQueue FIFO：若已有排队写入先执行，随后删除缓存文件，避免退出后残留。
        ioQueue.async { [weak self] in
            guard let self, let scope, let url = self.fileURL(baseURL: scope.baseURL, userID: scope.userID) else { return }
            try? FileManager.default.removeItem(at: url)
        }
    }

    private func write(_ file: FeedEpisodeCacheFile, baseURL: URL, userID: String) {
        guard let dir = directoryURL(), let url = fileURL(baseURL: baseURL, userID: userID) else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(file) else { return }
        try? data.write(to: url, options: [.atomic])
    }
}

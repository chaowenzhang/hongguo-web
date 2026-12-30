import CryptoKit
import Foundation

/// 首页 feed 缓存文件：按服务端 baseURL + 登录用户隔离，只保存展示用 HGDrama，不含 Cookie/Token。
struct HomeFeedCacheFile: Codable {
    static let currentSchemaVersion = 1

    var schemaVersion: Int
    var baseURL: String
    var userID: String
    var updatedAt: Date
    var categories: [String: HomeFeedCategoryCache]
}

/// 单个分类的候选池与随机播放状态（已展示 ID、上一轮首项）。
struct HomeFeedCategoryCache: Codable {
    var items: [HGDrama]
    var shownIDs: [String]
    var lastFirstID: String?
    var updatedAt: Date
}

/// 客户端洗牌结果。
struct HomeFeedShuffleResult {
    let order: [HGDrama]
    let shownIDs: Set<String>
    let lastFirstID: String?
}

/// 首页随机顺序策略：
/// - 每个分类独立维护已展示 ID 集合，未看过的排前面并随机洗牌；
/// - 一轮内不重复，全部看过后重置集合重新洗牌；
/// - 尽量保证新首项与上一次不同，实现“每次打开/换一批都不一样”。
enum HomeFeedShuffler {
    static let maxItems = 60

    static func order(
        pool: [HGDrama],
        shownIDs: Set<String>,
        lastFirstID: String?,
        maxItems: Int = HomeFeedShuffler.maxItems
    ) -> HomeFeedShuffleResult {
        var unique: [HGDrama] = []
        var seen = Set<String>()
        for item in pool where !item.seriesID.isEmpty {
            if seen.insert(item.seriesID).inserted {
                unique.append(item)
            }
            if unique.count >= maxItems { break }
        }
        guard !unique.isEmpty else {
            return HomeFeedShuffleResult(order: [], shownIDs: [], lastFirstID: lastFirstID)
        }

        let poolIDs = Set(unique.map(\.seriesID))
        var shown = shownIDs.intersection(poolIDs)
        if shown.count >= unique.count {
            // 一轮展示完毕，重置后重新开始
            shown.removeAll()
        }

        var unseen = unique.filter { !shown.contains($0.seriesID) }.shuffled()
        let seenItems = unique.filter { shown.contains($0.seriesID) }.shuffled()

        // 未看过的优先；若首项仍与上次相同，尽量换一个首项
        if unseen.count > 1, unseen.first?.seriesID == lastFirstID {
            let j = Int.random(in: 1..<unseen.count)
            unseen.swapAt(0, j)
        }
        var order = unseen + seenItems
        if order.count > 1, order.first?.seriesID == lastFirstID {
            if let idx = order.indices.first(where: { order[$0].seriesID != lastFirstID }) {
                order.swapAt(0, idx)
            }
        }
        return HomeFeedShuffleResult(
            order: order,
            shownIDs: shown,
            lastFirstID: order.first?.seriesID
        )
    }
}

/// 首页 feed 磁盘缓存：Application Support/GuokeTheater/HomeFeedCache/<scopeHash>.json。
/// 读取在调用线程同步完成（体积很小），写入经过 0.45s 防抖并放到后台队列，避免阻塞主线程。
final class HomeFeedCache {
    static let shared = HomeFeedCache()

    private let ioQueue = DispatchQueue(label: "com.chaowenzhang.hongguo.homefeedcache", qos: .utility)
    private var writeGeneration = 0
    private var pendingFile: HomeFeedCacheFile?
    private var pendingScope: (baseURL: URL, userID: String)?
    private let debounceInterval: TimeInterval = 0.45

    private init() {}

    private func directoryURL() -> URL? {
        guard let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }
        return base
            .appendingPathComponent("GuokeTheater", isDirectory: true)
            .appendingPathComponent("HomeFeedCache", isDirectory: true)
    }

    private func fileURL(baseURL: URL, userID: String) -> URL? {
        let scope = baseURL.absoluteString + "|" + userID
        let digest = SHA256.hash(data: Data(scope.utf8))
        let hex = digest.map { String(format: "%02x", Int($0)) }.joined()
        return directoryURL()?.appendingPathComponent(String(hex.prefix(32)) + ".json")
    }

    /// 同步读取当前 baseURL + 用户作用域的缓存；schema 不匹配或作用域不符时忽略。
    func load(baseURL: URL, userID: String) -> HomeFeedCacheFile? {
        guard let url = fileURL(baseURL: baseURL, userID: userID),
              let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        guard let file = try? decoder.decode(HomeFeedCacheFile.self, from: data) else { return nil }
        guard file.schemaVersion == HomeFeedCacheFile.currentSchemaVersion,
              file.baseURL == baseURL.absoluteString,
              file.userID == userID else { return nil }
        return file
    }

    /// 防抖异步写入；每次只保留最新快照。
    func scheduleSave(_ file: HomeFeedCacheFile, baseURL: URL, userID: String) {
        var snapshot = file
        snapshot.schemaVersion = HomeFeedCacheFile.currentSchemaVersion
        snapshot.baseURL = baseURL.absoluteString
        snapshot.userID = userID
        snapshot.updatedAt = Date()
        writeGeneration += 1
        let gen = writeGeneration
        pendingFile = snapshot
        pendingScope = (baseURL, userID)
        DispatchQueue.main.asyncAfter(deadline: .now() + debounceInterval) { [weak self] in
            guard let self, self.writeGeneration == gen else { return }
            let fileToWrite = self.pendingFile
            let scope = self.pendingScope
            self.pendingFile = nil
            self.pendingScope = nil
            guard let fileToWrite, let scope else { return }
            self.ioQueue.async { [weak self] in
                self?.write(fileToWrite, baseURL: scope.baseURL, userID: scope.userID)
            }
        }
    }

    /// 立即落盘待写入快照（例如退到后台）。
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

    /// 退出登录 / 切换账号或服务器时清理全部首页缓存。
    func clearAll() {
        writeGeneration += 1
        pendingFile = nil
        pendingScope = nil
        ioQueue.async { [weak self] in
            guard let dir = self?.directoryURL() else { return }
            try? FileManager.default.removeItem(at: dir)
        }
    }

    private func write(_ file: HomeFeedCacheFile, baseURL: URL, userID: String) {
        guard let dir = directoryURL(), let url = fileURL(baseURL: baseURL, userID: userID) else { return }
        let fm = FileManager.default
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(file) else { return }
        try? data.write(to: url, options: [.atomic])
    }
}

import Foundation
import Observation

struct UserLibraryItem: Codable, Identifiable, Hashable {
    var sid: String
    var title: String
    var cover: String
    var ep: Int
    var total: Int
    var copyright: String
    var at: Double

    var id: String { sid }
}

/// 本地追剧 / 观看历史（UserDefaults，沿用 Web 版 hg_fav / hg_history 键名与字段）。
@MainActor
@Observable
final class UserLibraryStore {
    private(set) var favorites: [UserLibraryItem] = []
    private(set) var history: [UserLibraryItem] = []

    private let favKey = "hg_fav"
    private let historyKey = "hg_history"
    private let maxItems = 200

    init() { load() }

    private func load() {
        let decoder = JSONDecoder()
        if let data = UserDefaults.standard.data(forKey: favKey),
           let arr = try? decoder.decode([UserLibraryItem].self, from: data) {
            favorites = Array(arr.prefix(maxItems))
        }
        if let data = UserDefaults.standard.data(forKey: historyKey),
           let arr = try? decoder.decode([UserLibraryItem].self, from: data) {
            history = Array(arr.prefix(maxItems))
        }
    }

    private func persist() {
        let encoder = JSONEncoder()
        if let data = try? encoder.encode(Array(favorites.prefix(maxItems))) {
            UserDefaults.standard.set(data, forKey: favKey)
        }
        if let data = try? encoder.encode(Array(history.prefix(maxItems))) {
            UserDefaults.standard.set(data, forKey: historyKey)
        }
    }

    func isFavorite(_ sid: String) -> Bool {
        favorites.contains { $0.sid == sid }
    }

    @discardableResult
    func toggleFavorite(sid: String, title: String, cover: String, ep: Int, total: Int, copyright: String) -> Bool {
        if let idx = favorites.firstIndex(where: { $0.sid == sid }) {
            favorites.remove(at: idx)
            persist()
            return false
        }
        favorites.insert(UserLibraryItem(sid: sid, title: title, cover: cover, ep: ep, total: total, copyright: copyright, at: Date().timeIntervalSince1970), at: 0)
        persist()
        return true
    }

    func syncFavoriteEpisode(sid: String, ep: Int) {
        guard let idx = favorites.firstIndex(where: { $0.sid == sid }) else { return }
        favorites[idx].ep = ep
        persist()
    }

    func removeFavorite(_ sid: String) {
        favorites.removeAll { $0.sid == sid }
        persist()
    }

    func touchHistory(sid: String, title: String, cover: String, ep: Int, total: Int, copyright: String) {
        history.removeAll { $0.sid == sid }
        history.insert(UserLibraryItem(sid: sid, title: title, cover: cover, ep: ep, total: total, copyright: copyright, at: Date().timeIntervalSince1970), at: 0)
        if history.count > maxItems { history = Array(history.prefix(maxItems)) }
        syncFavoriteEpisode(sid: sid, ep: ep)
        persist()
    }

    func clearHistory() {
        history.removeAll()
        persist()
    }

    func lastEpisode(for sid: String) -> Int? {
        guard let rec = history.first(where: { $0.sid == sid }), rec.ep > 0 else { return nil }
        return rec.ep
    }
}

/// 已发起的服务端下载任务记录。
@MainActor
@Observable
final class DownloadTasksStore {
    struct Entry: Codable, Identifiable, Hashable {
        let id: String
        let seriesId: String
        let title: String
        let rangeText: String
        let createdAt: Double
    }

    private(set) var entries: [Entry] = []
    private let key = "hg_native_download_tasks"

    init() {
        if let data = UserDefaults.standard.data(forKey: key),
           let arr = try? JSONDecoder().decode([Entry].self, from: data) {
            entries = arr
        }
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(entries) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    func add(id: String, seriesId: String, title: String, start: Int?, end: Int?) {
        guard !entries.contains(where: { $0.id == id }) else { return }
        let text: String
        if let start, let end, start != end { text = "第 \(start)-\(end) 集" }
        else if let start { text = "第 \(start) 集" }
        else { text = "整剧" }
        entries.insert(Entry(id: id, seriesId: seriesId, title: title, rangeText: text, createdAt: Date().timeIntervalSince1970), at: 0)
        if entries.count > 30 { entries = Array(entries.prefix(30)) }
        persist()
    }

    func remove(_ id: String) {
        entries.removeAll { $0.id == id }
        persist()
    }
}

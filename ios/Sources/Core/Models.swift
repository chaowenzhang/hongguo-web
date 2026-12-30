import Foundation

// MARK: - JSON / URL Helpers

/// JSON 编解码器工厂。服务端字段统一为 snake_case，模型通过显式 CodingKeys 映射，
/// 因此这里不启用自动 key 转换策略，避免与显式 raw value 冲突。
enum HGJSON {
    static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .useDefaultKeys
        return decoder
    }

    static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .useDefaultKeys
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }
}

/// 服务端返回字段类型偶尔不稳定的容错解码工具。
enum HGDecode {
    static func optString<K: CodingKey>(_ c: KeyedDecodingContainer<K>, _ key: K) -> String? {
        guard let v = try? c.decodeIfPresent(String.self, forKey: key) else { return nil }
        return v
    }

    static func string<K: CodingKey>(_ c: KeyedDecodingContainer<K>, _ key: K, default def: String = "") -> String {
        if let v = optString(c, key) { return v }
        if let v = optInt64(c, key) { return String(v) }
        if let v = optDouble(c, key) { return String(v) }
        return def
    }

    static func optDouble<K: CodingKey>(_ c: KeyedDecodingContainer<K>, _ key: K) -> Double? {
        if let v = try? c.decodeIfPresent(Double.self, forKey: key) { return v }
        if let s = optString(c, key) {
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            if let v = Double(t) { return v }
        }
        return nil
    }

    static func double<K: CodingKey>(_ c: KeyedDecodingContainer<K>, _ key: K, default def: Double = 0) -> Double {
        optDouble(c, key) ?? def
    }

    static func optInt<K: CodingKey>(_ c: KeyedDecodingContainer<K>, _ key: K) -> Int? {
        if let v = try? c.decodeIfPresent(Int.self, forKey: key) { return v }
        if let v = try? c.decodeIfPresent(Double.self, forKey: key) { return Int(v) }
        if let s = optString(c, key) {
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            if let v = Int(t) { return v }
            if let d = Double(t) { return Int(d) }
        }
        return nil
    }

    static func int<K: CodingKey>(_ c: KeyedDecodingContainer<K>, _ key: K, default def: Int = 0) -> Int {
        optInt(c, key) ?? def
    }

    static func optInt64<K: CodingKey>(_ c: KeyedDecodingContainer<K>, _ key: K) -> Int64? {
        if let v = try? c.decodeIfPresent(Int64.self, forKey: key) { return v }
        if let v = optInt(c, key) { return Int64(v) }
        return nil
    }

    static func int64<K: CodingKey>(_ c: KeyedDecodingContainer<K>, _ key: K, default def: Int64 = 0) -> Int64 {
        optInt64(c, key) ?? def
    }

    static func optBool<K: CodingKey>(_ c: KeyedDecodingContainer<K>, _ key: K) -> Bool? {
        if let v = try? c.decodeIfPresent(Bool.self, forKey: key) { return v }
        if let v = optInt(c, key) { return v != 0 }
        if let s = optString(c, key) {
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if t == "true" || t == "1" || t == "yes" { return true }
            if t == "false" || t == "0" || t == "no" { return false }
        }
        return nil
    }

    static func bool<K: CodingKey>(_ c: KeyedDecodingContainer<K>, _ key: K, default def: Bool = false) -> Bool {
        optBool(c, key) ?? def
    }

    static func stringArray<K: CodingKey>(_ c: KeyedDecodingContainer<K>, _ key: K) -> [String] {
        if let arr = try? c.decodeIfPresent([String].self, forKey: key) { return arr }
        if let s = optString(c, key), !s.isEmpty { return [s] }
        return []
    }

    static func stringDictionary<K: CodingKey>(_ c: KeyedDecodingContainer<K>, _ key: K) -> [String: String] {
        if let v = try? c.decodeIfPresent([String: String].self, forKey: key) { return v }
        return [:]
    }
}

/// 可承载任意 JSON 值的轻量类型（用于 /health 等开放结构字段）。
enum HGJSONValue: Codable, Equatable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case array([HGJSONValue])
    case object([String: HGJSONValue])
    case null

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
            return
        }
        if let v = try? container.decode(Bool.self) {
            self = .bool(v)
            return
        }
        if let v = try? container.decode(Double.self) {
            self = .number(v)
            return
        }
        if let v = try? container.decode(String.self) {
            self = .string(v)
            return
        }
        if let v = try? container.decode([HGJSONValue].self) {
            self = .array(v)
            return
        }
        if let v = try? container.decode([String: HGJSONValue].self) {
            self = .object(v)
            return
        }
        throw DecodingError.dataCorruptedError(in: container, debugDescription: "不支持的 JSON 值")
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let v): try container.encode(v)
        case .number(let v): try container.encode(v)
        case .bool(let v): try container.encode(v)
        case .array(let v): try container.encode(v)
        case .object(let v): try container.encode(v)
        case .null: try container.encodeNil()
        }
    }
}

/// 服务端地址与相对路径解析。
enum HGURL {
    static let defaultBaseURL = URL(string: "https://hg.kkgy.cc:2025")!

    /// 与服务端 /img 白名单保持一致。
    static let imageProxyHosts = [
        "fqnovelpic.com",
        "byteimg.com",
        "qznovelvod.com",
        "douyinpic.com",
        "pstatp.com",
    ]

    /// 将相对路径/绝对地址解析为完整 URL。
    static func resolve(_ raw: String, baseURL: URL = defaultBaseURL) -> URL? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty { return nil }
        if s.hasPrefix("//") {
            return URL(string: "https:" + s)
        }
        if let u = URL(string: s), u.scheme != nil {
            return u
        }
        return URL(string: s, relativeTo: baseURL)?.absoluteURL
    }

    static func isAllowedImageHost(_ host: String) -> Bool {
        let h = host.lowercased()
        for allowed in imageProxyHosts {
            if h == allowed || h.hasSuffix("." + allowed) { return true }
        }
        return false
    }

    /// 封面等图片统一优先走服务端 /img 代理（处理 HEIC 与域名白名单）。
    static func imageProxyURL(for raw: String, baseURL: URL = defaultBaseURL) -> URL? {
        guard let absolute = resolve(raw, baseURL: baseURL) else { return nil }
        let host = absolute.host?.lowercased() ?? ""
        guard isAllowedImageHost(host) else { return absolute }
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else { return absolute }
        let basePath = components.path.hasSuffix("/") ? String(components.path.dropLast()) : components.path
        components.path = basePath + "/img"
        components.queryItems = [URLQueryItem(name: "url", value: absolute.absoluteString)]
        return components.url ?? absolute
    }
}

// MARK: - Enums

enum HGRankBoard: String, CaseIterable, Codable {
    case recommend
    case hot
    case new

    var displayName: String {
        switch self {
        case .recommend: return "漫剧推荐榜"
        case .hot: return "漫剧热播榜"
        case .new: return "漫剧新剧榜"
        }
    }
}

enum HGGenre: String, CaseIterable, Codable {
    case shortPlay = "short_play"
    case comicSeries = "comic_series"
    case aiSeries = "ai_series"

    var displayName: String {
        switch self {
        case .shortPlay: return "短剧"
        case .comicSeries: return "漫剧"
        case .aiSeries: return "AI短剧"
        }
    }
}

// MARK: - Auth / User

struct HGUser: Codable, Identifiable, Equatable {
    let id: String
    let username: String
    let role: String
    let enabled: Bool
    let mustReset: Bool
    let createdAt: String
    let updatedAt: String
    let lastLoginAt: String

    enum CodingKeys: String, CodingKey {
        case id, username, role, enabled
        case mustReset = "must_reset"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case lastLoginAt = "last_login_at"
    }

    private enum AliasKeys: String, CodingKey {
        case mustResetCredentials = "must_reset_credentials"
    }

    init(id: String, username: String, role: String = "user", enabled: Bool = true,
         mustReset: Bool = false, createdAt: String = "", updatedAt: String = "",
         lastLoginAt: String = "") {
        self.id = id
        self.username = username
        self.role = role
        self.enabled = enabled
        self.mustReset = mustReset
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.lastLoginAt = lastLoginAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let alias = try? decoder.container(keyedBy: AliasKeys.self)
        id = HGDecode.string(c, .id)
        username = HGDecode.string(c, .username)
        role = HGDecode.string(c, .role, default: "user")
        enabled = HGDecode.bool(c, .enabled, default: true)
        let a = HGDecode.bool(c, .mustReset, default: false)
        let b = alias.map { HGDecode.bool($0, .mustResetCredentials, default: false) } ?? false
        mustReset = a || b
        createdAt = HGDecode.string(c, .createdAt)
        updatedAt = HGDecode.string(c, .updatedAt)
        lastLoginAt = HGDecode.string(c, .lastLoginAt)
    }

    var isAdmin: Bool { role == "admin" }
}

struct HGLoginResponse: Decodable {
    let ok: Bool
    let token: String
    let expiresAt: Int64?
    let user: HGUser
    let mustResetCredentials: Bool

    enum CodingKeys: String, CodingKey {
        case ok, token, user
        case expiresAt = "expires_at"
        case mustResetCredentials = "must_reset_credentials"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = HGDecode.bool(c, .ok, default: true)
        token = HGDecode.string(c, .token)
        expiresAt = HGDecode.optInt64(c, .expiresAt)
        user = (try? c.decode(HGUser.self, forKey: .user)) ?? HGUser(id: "", username: "")
        mustResetCredentials = HGDecode.bool(c, .mustResetCredentials, default: user.mustReset)
    }
}

struct HGAuthMeResponse: Decodable {
    let ok: Bool
    let user: HGUser
    let mustResetCredentials: Bool

    enum CodingKeys: String, CodingKey {
        case ok, user
        case mustResetCredentials = "must_reset_credentials"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = HGDecode.bool(c, .ok, default: true)
        user = (try? c.decode(HGUser.self, forKey: .user)) ?? HGUser(id: "", username: "")
        mustResetCredentials = HGDecode.bool(c, .mustResetCredentials, default: user.mustReset)
    }
}

struct HGCredentialsResponse: Decodable {
    let ok: Bool
    let user: HGUser
    let mustResetCredentials: Bool

    enum CodingKeys: String, CodingKey {
        case ok, user
        case mustResetCredentials = "must_reset_credentials"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = HGDecode.bool(c, .ok, default: true)
        user = (try? c.decode(HGUser.self, forKey: .user)) ?? HGUser(id: "", username: "")
        mustResetCredentials = HGDecode.bool(c, .mustResetCredentials, default: false)
    }
}

struct HGOKResponse: Decodable {
    let ok: Bool

    enum CodingKeys: String, CodingKey { case ok }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = HGDecode.bool(c, .ok, default: true)
    }
}

struct HGUsersResponse: Decodable {
    let ok: Bool
    let users: [HGUser]

    enum CodingKeys: String, CodingKey { case ok, users }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = HGDecode.bool(c, .ok, default: true)
        users = (try? c.decodeIfPresent([HGUser].self, forKey: .users)) ?? []
    }
}

struct HGUserResponse: Decodable {
    let ok: Bool
    let user: HGUser

    enum CodingKeys: String, CodingKey { case ok, user }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = HGDecode.bool(c, .ok, default: true)
        user = (try? c.decode(HGUser.self, forKey: .user)) ?? HGUser(id: "", username: "")
    }
}

struct HGDeleteUserResponse: Decodable {
    let ok: Bool
    let removed: Bool
    let id: String
    let username: String

    enum CodingKeys: String, CodingKey { case ok, removed, id, username }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = HGDecode.bool(c, .ok, default: true)
        removed = HGDecode.bool(c, .removed, default: false)
        id = HGDecode.string(c, .id)
        username = HGDecode.string(c, .username)
    }
}

// MARK: - Drama / Episode

struct HGDrama: Codable, Identifiable, Equatable {
    let seriesID: String
    let title: String
    let episodeCount: Int
    let score: Double?
    let playCount: Int
    let hot: String
    let copyright: String
    let cover: String
    let tags: [String]
    let abstract: String
    let vid: String
    let duration: Int
    let horizCover: String
    let rank: Int?
    let category: String
    let today: Bool?
    let commentCount: Int
    let streamPath: String?
    let episodesPath: String?
    let status: String
    let year: Int?

    enum CodingKeys: String, CodingKey {
        case seriesID = "series_id"
        case title
        case episodeCount = "episode_cnt"
        case score
        case playCount = "play_cnt"
        case hot
        case copyright
        case cover
        case tags
        case abstract
        case vid
        case duration
        case horizCover = "horiz_cover"
        case rank
        case category
        case today
        case commentCount = "comment_count"
        case streamPath = "stream_url"
        case episodesPath = "episodes_url"
        case status
        case year
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        seriesID = HGDecode.string(c, .seriesID)
        title = HGDecode.string(c, .title)
        episodeCount = HGDecode.int(c, .episodeCount)
        score = HGDecode.optDouble(c, .score)
        playCount = HGDecode.int(c, .playCount)
        hot = HGDecode.string(c, .hot)
        copyright = HGDecode.string(c, .copyright)
        cover = HGDecode.string(c, .cover)
        tags = HGDecode.stringArray(c, .tags)
        abstract = HGDecode.string(c, .abstract)
        vid = HGDecode.string(c, .vid)
        duration = HGDecode.int(c, .duration)
        horizCover = HGDecode.string(c, .horizCover)
        rank = HGDecode.optInt(c, .rank)
        category = HGDecode.string(c, .category)
        today = HGDecode.optBool(c, .today)
        commentCount = HGDecode.int(c, .commentCount)
        streamPath = HGDecode.optString(c, .streamPath)
        episodesPath = HGDecode.optString(c, .episodesPath)
        status = HGDecode.string(c, .status)
        year = HGDecode.optInt(c, .year)
    }

    init(seriesID: String, title: String, episodeCount: Int = 0, score: Double? = nil,
         playCount: Int = 0, hot: String = "", copyright: String = "", cover: String = "",
         tags: [String] = [], abstract: String = "", vid: String = "", duration: Int = 0,
         horizCover: String = "", rank: Int? = nil, category: String = "", today: Bool? = nil,
         commentCount: Int = 0, streamPath: String? = nil, episodesPath: String? = nil,
         status: String = "", year: Int? = nil) {
        self.seriesID = seriesID
        self.title = title
        self.episodeCount = episodeCount
        self.score = score
        self.playCount = playCount
        self.hot = hot
        self.copyright = copyright
        self.cover = cover
        self.tags = tags
        self.abstract = abstract
        self.vid = vid
        self.duration = duration
        self.horizCover = horizCover
        self.rank = rank
        self.category = category
        self.today = today
        self.commentCount = commentCount
        self.streamPath = streamPath
        self.episodesPath = episodesPath
        self.status = status
        self.year = year
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(seriesID, forKey: .seriesID)
        try c.encode(title, forKey: .title)
        try c.encode(episodeCount, forKey: .episodeCount)
        try c.encodeIfPresent(score, forKey: .score)
        try c.encode(playCount, forKey: .playCount)
        try c.encode(hot, forKey: .hot)
        try c.encode(copyright, forKey: .copyright)
        try c.encode(cover, forKey: .cover)
        try c.encode(tags, forKey: .tags)
        try c.encode(abstract, forKey: .abstract)
        try c.encode(vid, forKey: .vid)
        try c.encode(duration, forKey: .duration)
        try c.encode(horizCover, forKey: .horizCover)
        try c.encodeIfPresent(rank, forKey: .rank)
        try c.encode(category, forKey: .category)
        try c.encodeIfPresent(today, forKey: .today)
        try c.encode(commentCount, forKey: .commentCount)
        try c.encodeIfPresent(streamPath, forKey: .streamPath)
        try c.encodeIfPresent(episodesPath, forKey: .episodesPath)
        try c.encode(status, forKey: .status)
        try c.encodeIfPresent(year, forKey: .year)
    }

    var id: String { seriesID }
    var coverURL: URL? { HGURL.resolve(cover) }
    var description: String { abstract }
    var streamURL: URL? { streamPath.flatMap { HGURL.resolve($0) } }
    var episodesURL: URL? { episodesPath.flatMap { HGURL.resolve($0) } }

    func coverProxyURL(baseURL: URL = HGURL.defaultBaseURL) -> URL? {
        HGURL.imageProxyURL(for: cover, baseURL: baseURL)
    }
}

struct HGEpisode: Codable, Identifiable, Equatable {
    let index: Int
    let vid: String
    let title: String
    let duration: Int
    let cover: String
    let commentCount: Int
    let diggedCount: Int

    enum CodingKeys: String, CodingKey {
        case index, vid, title, duration, cover
        case commentCount = "comment_count"
        case diggedCount = "digged_count"
    }

    init(index: Int, vid: String, title: String = "", duration: Int = 0,
         cover: String = "", commentCount: Int = 0, diggedCount: Int = 0) {
        self.index = index
        self.vid = vid
        self.title = title
        self.duration = duration
        self.cover = cover
        self.commentCount = commentCount
        self.diggedCount = diggedCount
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        index = HGDecode.int(c, .index)
        vid = HGDecode.string(c, .vid)
        title = HGDecode.string(c, .title)
        duration = HGDecode.int(c, .duration)
        cover = HGDecode.string(c, .cover)
        commentCount = HGDecode.int(c, .commentCount)
        diggedCount = HGDecode.int(c, .diggedCount)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(index, forKey: .index)
        try c.encode(vid, forKey: .vid)
        try c.encode(title, forKey: .title)
        try c.encode(duration, forKey: .duration)
        try c.encode(cover, forKey: .cover)
        try c.encode(commentCount, forKey: .commentCount)
        try c.encode(diggedCount, forKey: .diggedCount)
    }

    var id: Int { index }
    var coverURL: URL? { HGURL.resolve(cover) }
}

struct HGDramaDetail: Codable, Equatable {
    let seriesID: String
    let title: String
    let abstract: String
    let copyright: String
    let episodeCount: Int
    let status: String
    let playCount: Int
    let followedCount: Int
    let createTime: Int
    let cover: String
    let categories: [String]
    let tags: [String]
    let celebrities: [[String: String]]

    enum CodingKeys: String, CodingKey {
        case seriesID = "series_id"
        case title, abstract, copyright, status, cover, tags, celebrities
        case episodeCount = "episode_cnt"
        case playCount = "play_cnt"
        case followedCount = "followed_cnt"
        case createTime = "create_time"
        case categories = "category"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        seriesID = HGDecode.string(c, .seriesID)
        title = HGDecode.string(c, .title)
        abstract = HGDecode.string(c, .abstract)
        copyright = HGDecode.string(c, .copyright)
        episodeCount = HGDecode.int(c, .episodeCount)
        status = HGDecode.string(c, .status)
        playCount = HGDecode.int(c, .playCount)
        followedCount = HGDecode.int(c, .followedCount)
        createTime = HGDecode.int(c, .createTime)
        cover = HGDecode.string(c, .cover)
        categories = HGDecode.stringArray(c, .categories)
        tags = HGDecode.stringArray(c, .tags)
        celebrities = (try? c.decodeIfPresent([[String: String]].self, forKey: .celebrities)) ?? []
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(seriesID, forKey: .seriesID)
        try c.encode(title, forKey: .title)
        try c.encode(abstract, forKey: .abstract)
        try c.encode(copyright, forKey: .copyright)
        try c.encode(episodeCount, forKey: .episodeCount)
        try c.encode(status, forKey: .status)
        try c.encode(playCount, forKey: .playCount)
        try c.encode(followedCount, forKey: .followedCount)
        try c.encode(createTime, forKey: .createTime)
        try c.encode(cover, forKey: .cover)
        try c.encode(categories, forKey: .categories)
        try c.encode(tags, forKey: .tags)
        try c.encode(celebrities, forKey: .celebrities)
    }

    var id: String { seriesID }
    var coverURL: URL? { HGURL.resolve(cover) }
    var description: String { abstract }
    var category: [String] { categories }
}

struct HGEpisodesResponse: Codable {
    let meta: HGDramaDetail
    let episodes: [HGEpisode]

    enum CodingKeys: String, CodingKey { case meta, episodes }

    init(meta: HGDramaDetail, episodes: [HGEpisode]) {
        self.meta = meta
        self.episodes = episodes
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        meta = (try? c.decodeIfPresent(HGDramaDetail.self, forKey: .meta)) ?? HGDramaDetail.empty
        episodes = (try? c.decodeIfPresent([HGEpisode].self, forKey: .episodes)) ?? []
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(meta, forKey: .meta)
        try c.encode(episodes, forKey: .episodes)
    }
}

extension HGDramaDetail {
    static let empty: HGDramaDetail = {
        let json = Data("{}".utf8)
        return try! HGJSON.makeDecoder().decode(HGDramaDetail.self, from: json)
    }()
}

// MARK: - List / Feed / Search / Filters

struct HGListPage<Item: Decodable>: Decodable {
    let items: [Item]
    let count: Int
    let hasMore: Bool
    let nextOffset: Int?

    enum CodingKeys: String, CodingKey {
        case items, count
        case hasMore = "has_more"
        case nextOffset = "next_offset"
    }

    init(items: [Item], count: Int? = nil, hasMore: Bool? = nil, nextOffset: Int? = nil) {
        self.items = items
        self.count = count ?? items.count
        self.hasMore = hasMore ?? !items.isEmpty
        self.nextOffset = nextOffset
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let decodedItems = (try? c.decodeIfPresent([Item].self, forKey: .items)) ?? []
        items = decodedItems
        count = HGDecode.int(c, .count, default: decodedItems.count)
        hasMore = HGDecode.bool(c, .hasMore, default: !decodedItems.isEmpty)
        nextOffset = HGDecode.optInt(c, .nextOffset)
    }

    func withFallbackOffset(_ offset: Int) -> HGListPage<Item> {
        HGListPage(items: items, count: count, hasMore: hasMore,
                   nextOffset: nextOffset ?? (offset + items.count))
    }
}

struct HGSearchResult: Decodable {
    let query: String
    let items: [HGDrama]
    let count: Int
    let hasMore: Bool
    let nextOffset: Int?

    enum CodingKeys: String, CodingKey {
        case query, count
        case items
        case results
        case hasMore = "has_more"
        case nextOffset = "next_offset"
    }

    init(query: String, items: [HGDrama], count: Int? = nil, hasMore: Bool? = nil, nextOffset: Int? = nil) {
        self.query = query
        self.items = items
        self.count = count ?? items.count
        self.hasMore = hasMore ?? !items.isEmpty
        self.nextOffset = nextOffset
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        query = HGDecode.string(c, .query)
        let rows = (try? c.decodeIfPresent([HGDrama].self, forKey: .results))
            ?? (try? c.decodeIfPresent([HGDrama].self, forKey: .items))
            ?? []
        items = rows
        count = HGDecode.int(c, .count, default: rows.count)
        hasMore = HGDecode.bool(c, .hasMore, default: !rows.isEmpty)
        nextOffset = HGDecode.optInt(c, .nextOffset)
    }

    func withFallbackOffset(_ offset: Int) -> HGSearchResult {
        HGSearchResult(query: query, items: items, count: count, hasMore: hasMore,
                       nextOffset: nextOffset ?? (offset + items.count))
    }
}

/// 筛选浏览条件（供 `APIClient.browse(genre:filter:)` 使用）。
struct HGSearchFilter: Equatable {
    var theme: [String] = []
    var setting: [String] = []
    var background: [String] = []
    var sort: String = "online_time"
    var gender: String? = nil
    var days: String? = nil
    var status: String? = nil
    var limit: Int = 60

    init(theme: [String] = [], setting: [String] = [], background: [String] = [],
         sort: String = "online_time", gender: String? = nil, days: String? = nil,
         status: String? = nil, limit: Int = 60) {
        self.theme = theme
        self.setting = setting
        self.background = background
        self.sort = sort
        self.gender = gender
        self.days = days
        self.status = status
        self.limit = limit
    }
}

struct HGFeedSection: Identifiable, Equatable {
    let id: String
    let title: String
    let items: [HGDrama]

    init(id: String, title: String, items: [HGDrama]) {
        self.id = id
        self.title = title
        self.items = items
    }
}

struct HGHomeData: Equatable {
    let recommended: [HGDrama]
    let latest: [HGDrama]
    let recommendName: String
    let latestName: String
    let latestMode: String

    init(recommended: [HGDrama], latest: [HGDrama], recommendName: String = "漫剧推荐榜",
         latestName: String = "最新上架", latestMode: String = "今日上新") {
        self.recommended = recommended
        self.latest = latest
        self.recommendName = recommendName
        self.latestName = latestName
        self.latestMode = latestMode
    }

    var sections: [HGFeedSection] {
        [
            HGFeedSection(id: "recommend", title: recommendName, items: recommended),
            HGFeedSection(id: "latest", title: latestName, items: latest),
        ]
    }
}

struct HGFiltersResponse: Decodable {
    let genre: String
    let name: String
    let rows: [HGFilterRow]

    enum CodingKeys: String, CodingKey { case genre, name, rows }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        genre = HGDecode.string(c, .genre)
        name = HGDecode.string(c, .name)
        rows = (try? c.decodeIfPresent([HGFilterRow].self, forKey: .rows)) ?? []
    }
}

struct HGFilterRow: Decodable, Equatable {
    let type: String
    let rowName: String
    let selectionType: String
    let items: [HGFilterItem]

    enum CodingKeys: String, CodingKey {
        case type, items
        case rowName = "row_name"
        case selectionType = "selection_type"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        type = HGDecode.string(c, .type)
        rowName = HGDecode.string(c, .rowName)
        selectionType = HGDecode.string(c, .selectionType)
        items = (try? c.decodeIfPresent([HGFilterItem].self, forKey: .items)) ?? []
    }
}

struct HGFilterItem: Decodable, Equatable {
    let id: String?
    let name: String?

    enum CodingKeys: String, CodingKey { case id, name }

    init(id: String?, name: String?) {
        self.id = id
        self.name = name
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let s = HGDecode.optString(c, .id) {
            id = s
        } else if let i = HGDecode.optInt(c, .id) {
            id = String(i)
        } else {
            id = nil
        }
        name = HGDecode.optString(c, .name)
    }
}

// MARK: - Seasons / Play / Stream

struct HGSeasonsResponse: Decodable {
    let seriesID: String
    let seriesTitle: String
    let baseTitle: String
    let season: Int
    let copyright: String
    let seasons: [HGSeasonOption]

    enum CodingKeys: String, CodingKey {
        case seriesID = "series_id"
        case seriesTitle = "series_title"
        case baseTitle = "base_title"
        case season, copyright, seasons
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        seriesID = HGDecode.string(c, .seriesID)
        seriesTitle = HGDecode.string(c, .seriesTitle)
        baseTitle = HGDecode.string(c, .baseTitle)
        season = HGDecode.int(c, .season, default: 1)
        copyright = HGDecode.string(c, .copyright)
        seasons = (try? c.decodeIfPresent([HGSeasonOption].self, forKey: .seasons)) ?? []
    }
}

struct HGSeasonOption: Decodable, Identifiable, Equatable {
    let seriesID: String
    let title: String
    let cover: String
    let episodeCount: Int
    let copyright: String
    let season: Int
    let score: Double?

    enum CodingKeys: String, CodingKey {
        case seriesID = "series_id"
        case title, cover, copyright, season, score
        case episodeCount = "episode_cnt"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        seriesID = HGDecode.string(c, .seriesID)
        title = HGDecode.string(c, .title)
        cover = HGDecode.string(c, .cover)
        episodeCount = HGDecode.int(c, .episodeCount)
        copyright = HGDecode.string(c, .copyright)
        season = HGDecode.int(c, .season, default: 1)
        score = HGDecode.optDouble(c, .score)
    }

    var id: String { seriesID }
    var coverURL: URL? { HGURL.resolve(cover) }
}

struct HGPlayResponse: Decodable {
    let seriesID: String
    let title: String
    let note: String
    let episodes: [HGPlayEpisode]

    enum CodingKeys: String, CodingKey {
        case seriesID = "series_id"
        case title, note, episodes
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        seriesID = HGDecode.string(c, .seriesID)
        title = HGDecode.string(c, .title)
        note = HGDecode.string(c, .note)
        episodes = (try? c.decodeIfPresent([HGPlayEpisode].self, forKey: .episodes)) ?? []
    }
}

struct HGPlayEpisode: Decodable, Equatable {
    let index: Int
    let vid: String
    let title: String
    let duration: Int
    let encryptedURL: String?
    let backup: [String]
    let size: Int64
    let definition: String
    let urlIsHTTP: Bool
    let codec: String
    let playable: Bool
    let streamPath: String

    enum CodingKeys: String, CodingKey {
        case index, vid, title, duration, backup, size, definition, codec, playable
        case encryptedURL = "encrypted_url"
        case urlIsHTTP = "url_is_http"
        case streamPath = "stream_url"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        index = HGDecode.int(c, .index)
        vid = HGDecode.string(c, .vid)
        title = HGDecode.string(c, .title)
        duration = HGDecode.int(c, .duration)
        encryptedURL = HGDecode.optString(c, .encryptedURL)
        backup = HGDecode.stringArray(c, .backup)
        size = HGDecode.int64(c, .size)
        definition = HGDecode.string(c, .definition)
        urlIsHTTP = HGDecode.bool(c, .urlIsHTTP, default: false)
        codec = HGDecode.string(c, .codec)
        playable = HGDecode.bool(c, .playable, default: true)
        streamPath = HGDecode.string(c, .streamPath)
    }

    var streamURL: URL? { HGURL.resolve(streamPath) }
}

struct HGPlayInfo: Equatable {
    let seriesID: String
    let title: String
    let episodeIndex: Int
    let episode: HGEpisode?
    let episodes: [HGEpisode]
    let streamURL: URL?
    let quality: String
    let videoInfo: HGVideoURLInfo?
    let nextEpisode: HGEpisode?
    let previousEpisode: HGEpisode?

    init(seriesID: String, title: String, episodeIndex: Int, episode: HGEpisode?,
         episodes: [HGEpisode], streamURL: URL?, quality: String,
         videoInfo: HGVideoURLInfo? = nil, nextEpisode: HGEpisode? = nil,
         previousEpisode: HGEpisode? = nil) {
        self.seriesID = seriesID
        self.title = title
        self.episodeIndex = episodeIndex
        self.episode = episode
        self.episodes = episodes
        self.streamURL = streamURL
        self.quality = quality
        self.videoInfo = videoInfo
        self.nextEpisode = nextEpisode
        self.previousEpisode = previousEpisode
    }
}

struct HGVideoURLInfo: Decodable, Equatable {
    let vid: String
    let url: String?
    let size: Int64
    let definition: String
    let codec: String
    let playable: Bool
    let detail: String?

    enum CodingKeys: String, CodingKey {
        case vid, url, size, definition, codec, playable, detail
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        vid = HGDecode.string(c, .vid)
        url = HGDecode.optString(c, .url)
        size = HGDecode.int64(c, .size)
        definition = HGDecode.string(c, .definition)
        codec = HGDecode.string(c, .codec)
        playable = HGDecode.bool(c, .playable, default: true)
        detail = HGDecode.optString(c, .detail)
    }

    var directURL: URL? { url.flatMap { HGURL.resolve($0) } }
}

struct HGPrewarmResponse: Decodable, Equatable {
    let ok: Bool
    let vid: String
    let state: String

    enum CodingKeys: String, CodingKey { case ok, vid, state }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = HGDecode.bool(c, .ok, default: true)
        vid = HGDecode.string(c, .vid)
        state = HGDecode.string(c, .state)
    }
}

struct HGTranscodeResponse: Decodable, Equatable {
    let ok: Bool?
    let vid: String
    let state: String
    let error: String?

    enum CodingKeys: String, CodingKey { case ok, vid, state, error }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = HGDecode.optBool(c, .ok)
        vid = HGDecode.string(c, .vid)
        state = HGDecode.string(c, .state)
        error = HGDecode.optString(c, .error)
    }
}

struct HGMetricsFailure: Decodable, Equatable {
    let seriesID: String
    let error: String

    enum CodingKeys: String, CodingKey {
        case seriesID = "series_id"
        case error
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        seriesID = HGDecode.string(c, .seriesID)
        error = HGDecode.string(c, .error)
    }
}

struct HGMetricsResponse: Decodable {
    let count: Int
    let items: [HGDramaDetail]
    let failed: [HGMetricsFailure]

    enum CodingKeys: String, CodingKey { case count, items, failed }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        count = HGDecode.int(c, .count)
        items = (try? c.decodeIfPresent([HGDramaDetail].self, forKey: .items)) ?? []
        failed = (try? c.decodeIfPresent([HGMetricsFailure].self, forKey: .failed)) ?? []
    }
}

// MARK: - Share

struct HGShareResult: Decodable {
    let ok: Bool
    let shareURL: String?
    let landingURL: String?
    let redirects: Int
    let pageType: String
    let contentType: String
    let seriesID: String
    let title: String
    let cover: String
    let intro: String
    let episodeCount: Int
    let episode: HGShareEpisode?
    let meta: HGDramaDetail?
    let candidates: [HGDrama]
    let copyright: String
    let matchedBy: String
    let verified: Bool
    let episodesPath: String

    enum CodingKeys: String, CodingKey {
        case ok, redirects
        case seriesID = "series_id"
        case shareURL = "share_url"
        case landingURL = "landing_url"
        case pageType = "page_type"
        case contentType = "content_type"
        case title, cover, intro, episode, meta, candidates, copyright, verified
        case episodeCount = "episode_cnt"
        case matchedBy = "matched_by"
        case episodesPath = "episodes_url"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = HGDecode.bool(c, .ok, default: true)
        shareURL = HGDecode.optString(c, .shareURL)
        landingURL = HGDecode.optString(c, .landingURL)
        redirects = HGDecode.int(c, .redirects)
        pageType = HGDecode.string(c, .pageType)
        contentType = HGDecode.string(c, .contentType)
        seriesID = HGDecode.string(c, .seriesID)
        title = HGDecode.string(c, .title)
        cover = HGDecode.string(c, .cover)
        intro = HGDecode.string(c, .intro)
        episodeCount = HGDecode.int(c, .episodeCount)
        episode = try? c.decodeIfPresent(HGShareEpisode.self, forKey: .episode)
        meta = try? c.decodeIfPresent(HGDramaDetail.self, forKey: .meta)
        candidates = (try? c.decodeIfPresent([HGDrama].self, forKey: .candidates)) ?? []
        copyright = HGDecode.string(c, .copyright)
        matchedBy = HGDecode.string(c, .matchedBy)
        verified = HGDecode.bool(c, .verified, default: false)
        episodesPath = HGDecode.string(c, .episodesPath)
    }

    var coverURL: URL? { HGURL.resolve(cover) }
}

struct HGShareEpisode: Decodable, Equatable {
    let index: Int
    let vid: String
    let total: Int

    enum CodingKeys: String, CodingKey { case index, vid, total }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        index = HGDecode.int(c, .index)
        vid = HGDecode.string(c, .vid)
        total = HGDecode.int(c, .total)
    }
}

// MARK: - Download

struct HGDownloadTask: Decodable, Identifiable, Equatable {
    let id: String
    let seriesID: String
    let title: String
    let dir: String
    let total: Int
    let done: Int
    let failed: [HGDownloadFailedItem]
    let maxRetries: Int
    let status: String
    let error: String?
    let reused: Bool
    let startedAt: Int64
    let finishedAt: Int64

    enum CodingKeys: String, CodingKey {
        case id, title, dir, total, done, failed, status, error, reused
        case seriesID = "series_id"
        case maxRetries = "max_retries"
        case startedAt = "started_at"
        case finishedAt = "finished_at"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = HGDecode.string(c, .id)
        seriesID = HGDecode.string(c, .seriesID)
        title = HGDecode.string(c, .title)
        dir = HGDecode.string(c, .dir)
        total = HGDecode.int(c, .total)
        done = HGDecode.int(c, .done)
        failed = (try? c.decodeIfPresent([HGDownloadFailedItem].self, forKey: .failed)) ?? []
        maxRetries = HGDecode.int(c, .maxRetries, default: 3)
        status = HGDecode.string(c, .status)
        error = HGDecode.optString(c, .error)
        reused = HGDecode.bool(c, .reused, default: false)
        startedAt = HGDecode.int64(c, .startedAt)
        finishedAt = HGDecode.int64(c, .finishedAt)
    }

    var isRunning: Bool { status == "running" }
    var progress: Double {
        total > 0 ? Double(done) / Double(total) : 0
    }
}

struct HGDownloadFailedItem: Decodable, Equatable {
    let index: Int
    let error: String
    let retries: Int

    enum CodingKeys: String, CodingKey { case index, error, retries }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        index = HGDecode.int(c, .index)
        error = HGDecode.string(c, .error)
        retries = HGDecode.int(c, .retries)
    }
}

struct HGDownloadTaskResponse: Decodable {
    let ok: Bool
    let task: HGDownloadTask

    enum CodingKeys: String, CodingKey { case ok, task }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = HGDecode.bool(c, .ok, default: true)
        task = try c.decode(HGDownloadTask.self, forKey: .task)
    }
}

// MARK: - Emby

struct HGEmbyTaskProgress: Decodable, Equatable {
    let total: Int
    let done: Int
    let written: Int
    let phase: String
    let seasonsTotal: Int
    let seasonsDone: Int
    let episodesTotal: Int
    let episodesDone: Int
    let currentSeason: Int
    let currentEpisodesTotal: Int
    let currentEpisodesDone: Int

    enum CodingKeys: String, CodingKey {
        case total, done, written, phase
        case seasonsTotal = "seasons_total"
        case seasonsDone = "seasons_done"
        case episodesTotal = "episodes_total"
        case episodesDone = "episodes_done"
        case currentSeason = "current_season"
        case currentEpisodesTotal = "current_episodes_total"
        case currentEpisodesDone = "current_episodes_done"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        total = HGDecode.int(c, .total)
        done = HGDecode.int(c, .done)
        written = HGDecode.int(c, .written)
        phase = HGDecode.string(c, .phase)
        seasonsTotal = HGDecode.int(c, .seasonsTotal)
        seasonsDone = HGDecode.int(c, .seasonsDone)
        episodesTotal = HGDecode.int(c, .episodesTotal)
        episodesDone = HGDecode.int(c, .episodesDone)
        currentSeason = HGDecode.int(c, .currentSeason)
        currentEpisodesTotal = HGDecode.int(c, .currentEpisodesTotal)
        currentEpisodesDone = HGDecode.int(c, .currentEpisodesDone)
    }
}

struct HGEmbyTask: Decodable, Identifiable, Equatable {
    let id: String
    let type: String
    let seriesID: String
    let seriesIDs: [String]
    let title: String
    let status: String
    let message: String
    let error: String
    let progress: HGEmbyTaskProgress
    let force: Bool
    let deleteFiles: Bool
    let periodic: Bool
    let seriesTitles: [String: String]
    let createdBy: String
    let createdAt: String
    let updatedAt: String
    let startedAt: String
    let finishedAt: String

    enum CodingKeys: String, CodingKey {
        case id, type, title, status, message, error, progress, force, periodic
        case seriesID = "series_id"
        case seriesIDs = "series_ids"
        case deleteFiles = "delete_files"
        case seriesTitles = "series_titles"
        case createdBy = "created_by"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case startedAt = "started_at"
        case finishedAt = "finished_at"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = HGDecode.string(c, .id)
        type = HGDecode.string(c, .type)
        seriesID = HGDecode.string(c, .seriesID)
        seriesIDs = HGDecode.stringArray(c, .seriesIDs)
        title = HGDecode.string(c, .title)
        status = HGDecode.string(c, .status)
        message = HGDecode.string(c, .message)
        error = HGDecode.string(c, .error)
        progress = (try? c.decodeIfPresent(HGEmbyTaskProgress.self, forKey: .progress))
            ?? HGEmbyTaskProgress.empty
        force = HGDecode.bool(c, .force, default: false)
        deleteFiles = HGDecode.bool(c, .deleteFiles, default: false)
        periodic = HGDecode.bool(c, .periodic, default: false)
        seriesTitles = HGDecode.stringDictionary(c, .seriesTitles)
        createdBy = HGDecode.string(c, .createdBy)
        createdAt = HGDecode.string(c, .createdAt)
        updatedAt = HGDecode.string(c, .updatedAt)
        startedAt = HGDecode.string(c, .startedAt)
        finishedAt = HGDecode.string(c, .finishedAt)
    }

    var isActive: Bool { status == "queued" || status == "running" }
    var isFailed: Bool { status == "failed" }
}

extension HGEmbyTaskProgress {
    static let empty = HGEmbyTaskProgress.emptyValue

    private static let emptyValue: HGEmbyTaskProgress = {
        let json = Data("{}".utf8)
        return try! HGJSON.makeDecoder().decode(HGEmbyTaskProgress.self, from: json)
    }()
}

struct HGEmbyLibraryEntry: Decodable, Equatable {
    let seriesID: String
    let title: String
    let folder: String
    let status: String
    let episodeCount: Int
    let lastSyncAt: String
    let lastError: String
    let addedAt: String
    let addedBy: String
    let categories: [String]
    let abstract: String
    let cover: String
    let groupID: String
    let baseTitle: String
    let season: Int
    let copyright: String

    enum CodingKeys: String, CodingKey {
        case seriesID = "series_id"
        case title, folder, status, abstract, cover, season, copyright
        case episodeCount = "episode_count"
        case lastSyncAt = "last_sync_at"
        case lastError = "last_error"
        case addedAt = "added_at"
        case addedBy = "added_by"
        case categories
        case groupID = "group_id"
        case baseTitle = "base_title"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        seriesID = HGDecode.string(c, .seriesID)
        title = HGDecode.string(c, .title)
        folder = HGDecode.string(c, .folder)
        status = HGDecode.string(c, .status)
        episodeCount = HGDecode.int(c, .episodeCount)
        lastSyncAt = HGDecode.string(c, .lastSyncAt)
        lastError = HGDecode.string(c, .lastError)
        addedAt = HGDecode.string(c, .addedAt)
        addedBy = HGDecode.string(c, .addedBy)
        categories = HGDecode.stringArray(c, .categories)
        abstract = HGDecode.string(c, .abstract)
        cover = HGDecode.string(c, .cover)
        groupID = HGDecode.string(c, .groupID)
        baseTitle = HGDecode.string(c, .baseTitle)
        season = HGDecode.int(c, .season, default: 1)
        copyright = HGDecode.string(c, .copyright)
    }

    var coverURL: URL? { HGURL.resolve(cover) }
}

struct HGEmbySeasonOption: Decodable, Identifiable, Equatable {
    let seriesID: String
    let title: String
    let season: Int
    let episodeCount: Int
    let copyright: String
    let cover: String
    let current: Bool
    let tracked: Bool

    enum CodingKeys: String, CodingKey {
        case seriesID = "series_id"
        case title, season, copyright, cover, current, tracked
        case episodeCount = "episode_cnt"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        seriesID = HGDecode.string(c, .seriesID)
        title = HGDecode.string(c, .title)
        season = HGDecode.int(c, .season, default: 1)
        episodeCount = HGDecode.int(c, .episodeCount)
        copyright = HGDecode.string(c, .copyright)
        cover = HGDecode.string(c, .cover)
        current = HGDecode.bool(c, .current, default: false)
        tracked = HGDecode.bool(c, .tracked, default: false)
    }

    var id: String { seriesID }
}

struct HGEmbySeasonsResponse: Decodable {
    let ok: Bool
    let seriesID: String
    let baseTitle: String
    let copyright: String
    let season: Int
    let seasons: [HGEmbySeasonOption]

    enum CodingKeys: String, CodingKey {
        case ok, copyright, season, seasons
        case seriesID = "series_id"
        case baseTitle = "base_title"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = HGDecode.bool(c, .ok, default: true)
        seriesID = HGDecode.string(c, .seriesID)
        baseTitle = HGDecode.string(c, .baseTitle)
        copyright = HGDecode.string(c, .copyright)
        season = HGDecode.int(c, .season, default: 1)
        seasons = (try? c.decodeIfPresent([HGEmbySeasonOption].self, forKey: .seasons)) ?? []
    }
}

struct HGEmbyPlayError: Decodable, Equatable {
    let at: String
    let vid: String
    let status: Int
    let detail: String
    let code: String

    enum CodingKeys: String, CodingKey { case at, vid, status, detail, code }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        at = HGDecode.string(c, .at)
        vid = HGDecode.string(c, .vid)
        status = HGDecode.int(c, .status)
        detail = HGDecode.string(c, .detail)
        code = HGDecode.string(c, .code)
    }
}

struct HGEmbyNotifyResult: Decodable, Equatable {
    let at: String
    let ok: Bool
    let status: Int
    let error: String

    enum CodingKeys: String, CodingKey { case at, ok, status, error }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        at = HGDecode.string(c, .at)
        ok = HGDecode.bool(c, .ok, default: false)
        status = HGDecode.int(c, .status)
        error = HGDecode.string(c, .error)
    }
}

struct HGEmbySeriesStatus: Decodable, Equatable {
    let seriesID: String
    let tracked: Bool
    let entry: HGEmbyLibraryEntry?
    let activeTask: HGEmbyTask?
    let lastTask: HGEmbyTask?

    enum CodingKeys: String, CodingKey {
        case seriesID = "series_id"
        case tracked, entry
        case activeTask = "active_task"
        case lastTask = "last_task"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        seriesID = HGDecode.string(c, .seriesID)
        tracked = HGDecode.bool(c, .tracked, default: false)
        entry = try? c.decodeIfPresent(HGEmbyLibraryEntry.self, forKey: .entry)
        activeTask = try? c.decodeIfPresent(HGEmbyTask.self, forKey: .activeTask)
        lastTask = try? c.decodeIfPresent(HGEmbyTask.self, forKey: .lastTask)
    }
}

struct HGEmbyStatus: Decodable, Equatable {
    let ok: Bool
    let libraryDir: String
    let quality: String
    let streamBaseURL: String
    let embyNotifyEnabled: Bool
    let syncIntervalMin: Int
    let tracked: [HGEmbyLibraryEntry]
    let tasks: [HGEmbyTask]
    let recentPlayErrors: [HGEmbyPlayError]
    let lastSyncAt: String
    let lastEmbyNotify: HGEmbyNotifyResult?
    let currentTaskID: String
    let queueIDs: [String]
    let queuedCount: Int
    let series: HGEmbySeriesStatus?

    enum CodingKeys: String, CodingKey {
        case ok, quality, tracked, tasks, series
        case libraryDir = "library_dir"
        case streamBaseURL = "stream_base_url"
        case embyNotifyEnabled = "emby_notify_enabled"
        case syncIntervalMin = "sync_interval_min"
        case recentPlayErrors = "recent_play_errors"
        case lastSyncAt = "last_sync_at"
        case lastEmbyNotify = "last_emby_notify"
        case currentTaskID = "current_task_id"
        case queueIDs = "queue_ids"
        case queuedCount = "queued_count"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = HGDecode.bool(c, .ok, default: true)
        libraryDir = HGDecode.string(c, .libraryDir)
        quality = HGDecode.string(c, .quality)
        streamBaseURL = HGDecode.string(c, .streamBaseURL)
        embyNotifyEnabled = HGDecode.bool(c, .embyNotifyEnabled, default: false)
        syncIntervalMin = HGDecode.int(c, .syncIntervalMin)
        tracked = (try? c.decodeIfPresent([HGEmbyLibraryEntry].self, forKey: .tracked)) ?? []
        tasks = (try? c.decodeIfPresent([HGEmbyTask].self, forKey: .tasks)) ?? []
        recentPlayErrors = (try? c.decodeIfPresent([HGEmbyPlayError].self, forKey: .recentPlayErrors)) ?? []
        lastSyncAt = HGDecode.string(c, .lastSyncAt)
        lastEmbyNotify = try? c.decodeIfPresent(HGEmbyNotifyResult.self, forKey: .lastEmbyNotify)
        currentTaskID = HGDecode.string(c, .currentTaskID)
        queueIDs = HGDecode.stringArray(c, .queueIDs)
        queuedCount = HGDecode.int(c, .queuedCount)
        series = try? c.decodeIfPresent(HGEmbySeriesStatus.self, forKey: .series)
    }

    var activeTask: HGEmbyTask? {
        guard !currentTaskID.isEmpty else { return nil }
        return tasks.first(where: { $0.id == currentTaskID })
    }

    var queuedTasks: [HGEmbyTask] {
        queueIDs.compactMap { id in tasks.first(where: { $0.id == id }) }
    }
}

struct HGEmbyAddResponse: Decodable {
    let ok: Bool
    let skipped: Bool?
    let skippedIDs: [String]
    let task: HGEmbyTask?
    let queued: Bool?
    let message: String?

    enum CodingKeys: String, CodingKey {
        case ok, skipped, task, queued, message
        case skippedIDs = "skipped_ids"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = HGDecode.bool(c, .ok, default: true)
        skipped = HGDecode.optBool(c, .skipped)
        skippedIDs = HGDecode.stringArray(c, .skippedIDs)
        task = try? c.decodeIfPresent(HGEmbyTask.self, forKey: .task)
        queued = HGDecode.optBool(c, .queued)
        message = HGDecode.optString(c, .message)
    }
}

struct HGEmbySyncResult: Decodable, Equatable {
    let seriesID: String
    let ok: Bool
    let task: HGEmbyTask?
    let queued: Bool?
    let error: String?

    enum CodingKeys: String, CodingKey {
        case seriesID = "series_id"
        case ok, task, queued, error
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        seriesID = HGDecode.string(c, .seriesID)
        ok = HGDecode.bool(c, .ok, default: false)
        task = try? c.decodeIfPresent(HGEmbyTask.self, forKey: .task)
        queued = HGDecode.optBool(c, .queued)
        error = HGDecode.optString(c, .error)
    }
}

struct HGEmbySyncResponse: Decodable {
    let ok: Bool
    let task: HGEmbyTask?
    let queued: Bool?
    let results: [HGEmbySyncResult]?

    enum CodingKeys: String, CodingKey { case ok, task, queued, results }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = HGDecode.bool(c, .ok, default: true)
        task = try? c.decodeIfPresent(HGEmbyTask.self, forKey: .task)
        queued = HGDecode.optBool(c, .queued)
        results = try? c.decodeIfPresent([HGEmbySyncResult].self, forKey: .results)
    }
}

// MARK: - Misc API Models

struct HGHealth: Decodable {
    let ok: Bool
    let uptimeS: Int64
    let apiHost: String
    let signBackends: [HGSignBackend]
    let playback: HGJSONValue?
    let clientEvents: [HGJSONValue]

    enum CodingKeys: String, CodingKey {
        case ok, playback
        case uptimeS = "uptime_s"
        case apiHost = "api_host"
        case signBackends = "sign_backends"
        case clientEvents = "client_events"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = HGDecode.bool(c, .ok, default: false)
        uptimeS = HGDecode.int64(c, .uptimeS)
        apiHost = HGDecode.string(c, .apiHost)
        signBackends = (try? c.decodeIfPresent([HGSignBackend].self, forKey: .signBackends)) ?? []
        playback = try? c.decodeIfPresent(HGJSONValue.self, forKey: .playback)
        clientEvents = (try? c.decodeIfPresent([HGJSONValue].self, forKey: .clientEvents)) ?? []
    }
}

struct HGSignBackend: Decodable, Equatable {
    let url: String
    let ready: Bool
    let probe: String

    enum CodingKeys: String, CodingKey { case url, ready, probe }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        url = HGDecode.string(c, .url)
        ready = HGDecode.bool(c, .ready, default: false)
        probe = HGDecode.string(c, .probe)
    }
}

struct HGAPIKeyInfo: Decodable {
    let apiKey: String
    let note: String
    let ratePerMin: Int

    enum CodingKeys: String, CodingKey {
        case apiKey = "api_key"
        case note
        case ratePerMin = "rate_per_min"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        apiKey = HGDecode.string(c, .apiKey)
        note = HGDecode.string(c, .note)
        ratePerMin = HGDecode.int(c, .ratePerMin)
    }
}

struct HGStatsResponse: Decodable {
    let uptimeS: Int64
    let requests: Int
    let errors: Int
    let risk: Int
    let authFail: Int
    let cacheBackend: String
    let signBackends: [HGSignBackend]
    let enabledKeys: Int

    enum CodingKeys: String, CodingKey {
        case requests, errors, risk
        case uptimeS = "uptime_s"
        case authFail = "auth_fail"
        case cacheBackend = "cache_backend"
        case signBackends = "sign_backends"
        case enabledKeys = "enabled_keys"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        uptimeS = HGDecode.int64(c, .uptimeS)
        requests = HGDecode.int(c, .requests)
        errors = HGDecode.int(c, .errors)
        risk = HGDecode.int(c, .risk)
        authFail = HGDecode.int(c, .authFail)
        cacheBackend = HGDecode.string(c, .cacheBackend)
        signBackends = (try? c.decodeIfPresent([HGSignBackend].self, forKey: .signBackends)) ?? []
        enabledKeys = HGDecode.int(c, .enabledKeys)
    }
}

struct HGAPIKeyEntry: Decodable, Equatable {
    let key: String
    let note: String
    let enabled: Bool
    let createdAt: String

    enum CodingKeys: String, CodingKey {
        case key, note, enabled
        case createdAt = "createdAt"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        key = HGDecode.string(c, .key)
        note = HGDecode.string(c, .note)
        enabled = HGDecode.bool(c, .enabled, default: true)
        createdAt = HGDecode.string(c, .createdAt)
    }
}

struct HGKeysResponse: Decodable {
    let keys: [HGAPIKeyEntry]
    let enabledCount: Int

    enum CodingKeys: String, CodingKey {
        case keys
        case enabledCount = "enabled_count"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        keys = (try? c.decodeIfPresent([HGAPIKeyEntry].self, forKey: .keys)) ?? []
        enabledCount = HGDecode.int(c, .enabledCount)
    }
}

struct HGKeyGenerateResponse: Decodable {
    let ok: Bool
    let key: String
    let note: String

    enum CodingKeys: String, CodingKey { case ok, key, note }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = HGDecode.bool(c, .ok, default: true)
        key = HGDecode.string(c, .key)
        note = HGDecode.string(c, .note)
    }
}

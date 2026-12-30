import Foundation
import OSLog

private let apiSessionLog = Logger(subsystem: "com.chaowenzhang.hongguo", category: "Session")

/// 统一 API 错误。
enum APIError: Error, LocalizedError, Equatable {
    case unauthorized
    /// 服务端返回非 2xx：携带 HTTP 状态码与服务端 detail/message。
    case http(Int, String)
    case server(String)
    case decoding
    case network
    case invalidURL

    var errorDescription: String? {
        switch self {
        case .unauthorized:
            return "未登录或会话已过期，请重新登录"
        case .http(_, let message):
            return message
        case .server(let message):
            return message
        case .decoding:
            return "数据解析失败"
        case .network:
            return "网络连接失败，请稍后重试"
        case .invalidURL:
            return "无效的请求地址"
        }
    }
}

extension Notification.Name {
    /// 任意 API 请求收到 401 或登录重定向时发出，SessionStore 监听后自动登出。
    static let hgAPIUnauthorized = Notification.Name("com.chaowenzhang.hongguo.apiUnauthorized")
}

/// 拦截服务端 302 到 /login 或 /setup 的跳转，避免把登录页 HTML 当作 JSON 解析。
private final class HGRedirectDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        let path = request.url?.path ?? ""
        if path == "/login" || path == "/setup" {
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }
}

/// 果壳剧场服务端 API 客户端（零第三方依赖，URLSession async/await）。
final class APIClient {
    static let shared = APIClient()
    static let defaultBaseURL = HGURL.defaultBaseURL

    let baseURL: URL
    private let session: URLSession
    private let redirectDelegate: HGRedirectDelegate

    private static let streamUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148 GuokeTheater/1.0"

    /// - Parameters:
    ///   - baseURL: 服务端地址，默认 https://hg.kkgy.cc:2025。
    ///   - session: 可注入自定义 URLSession（测试用）；默认配置共享 Cookie 存储。
    init(baseURL: URL = APIClient.defaultBaseURL, session: URLSession? = nil) {
        self.baseURL = baseURL
        let delegate = HGRedirectDelegate()
        self.redirectDelegate = delegate
        if let session = session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.default
            config.httpCookieStorage = .shared
            config.httpCookieAcceptPolicy = .always
            config.httpShouldSetCookies = true
            config.requestCachePolicy = .reloadIgnoringLocalCacheData
            config.timeoutIntervalForRequest = 30
            config.timeoutIntervalForResource = 120
            config.httpAdditionalHeaders = ["Accept": "application/json"]
            self.session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        }
    }

    // MARK: - Core Request

    /// 构造相对路径 URL（保留 baseURL 可能带的前缀路径）。
    func buildURL(path: String, query: [URLQueryItem] = []) -> URL? {
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else { return nil }
        var basePath = components.path
        while basePath.hasSuffix("/") { basePath.removeLast() }
        let suffix = path.hasPrefix("/") ? path : "/" + path
        components.path = basePath + suffix
        components.queryItems = query.isEmpty ? nil : query
        return components.url
    }

    /// 通用 JSON 请求：自动附加 Bearer 会话、校验状态码并解码。
    func request<T: Decodable>(method: String = "GET", path: String,
                               query: [URLQueryItem] = [], body: Data? = nil,
                               headers: [String: String] = [:]) async throws -> T {
        let data = try await perform(method: method, path: path, query: query, body: body, headers: headers)
        do {
            return try HGJSON.makeDecoder().decode(T.self, from: data)
        } catch {
            throw APIError.decoding
        }
    }

    private func perform(method: String, path: String, query: [URLQueryItem],
                         body: Data?, headers: [String: String]) async throws -> Data {
        guard let url = buildURL(path: path, query: query) else {
            throw APIError.invalidURL
        }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = 30
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body = body {
            req.httpBody = body
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        for (key, value) in headers {
            req.setValue(value, forHTTPHeaderField: key)
        }
        if let token = await KeychainStore.shared.loadToken(), !token.isEmpty {
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: req)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch {
            throw APIError.network
        }

        guard let http = response as? HTTPURLResponse else {
            throw APIError.network
        }
        if http.statusCode == 401 {
            if path != "/api/auth/login" {
                await handleUnauthorized()
            }
            throw APIError.unauthorized
        }
        if (300..<400).contains(http.statusCode) {
            let location = http.value(forHTTPHeaderField: "Location") ?? ""
            if location.contains("/login") || location.contains("/setup") {
                await handleUnauthorized()
                throw APIError.unauthorized
            }
            throw APIError.http(http.statusCode, "HTTP \(http.statusCode)")
        }
        guard (200..<300).contains(http.statusCode) else {
            throw APIError.http(http.statusCode, Self.errorMessage(from: data, status: http.statusCode))
        }
        return data
    }

    private func handleUnauthorized() async {
        await KeychainStore.shared.clearSession(baseURL: baseURL)
        NotificationCenter.default.post(name: .hgAPIUnauthorized, object: nil)
    }

    private func encodeBody<T: Encodable>(_ value: T) throws -> Data {
        do {
            return try HGJSON.makeEncoder().encode(value)
        } catch {
            throw APIError.decoding
        }
    }

    private static func errorMessage(from data: Data, status: Int) -> String {
        if let json = try? JSONSerialization.jsonObject(with: data),
           let object = json as? [String: Any] {
            for key in ["detail", "error", "message"] {
                if let s = object[key] as? String, !s.isEmpty {
                    return s
                }
            }
        }
        if let text = String(data: data, encoding: .utf8), !text.isEmpty {
            return text
        }
        return "HTTP \(status)"
    }

    // MARK: - Auth

    func login(username: String, password: String) async throws -> HGLoginResponse {
        struct Body: Encodable {
            let username: String
            let password: String
        }
        let data = try encodeBody(Body(username: username, password: password))
        let response: HGLoginResponse = try await request(method: "POST", path: "/api/auth/login", body: data)
        if !response.token.isEmpty {
            do {
                try await KeychainStore.shared.saveSession(
                    token: response.token,
                    expiresAt: response.expiresAt,
                    baseURL: baseURL
                )
            } catch {
                // saveSession 内部已尝试 UserDefaults 兜底并写入持久 Cookie；这里只记录 Keychain OSStatus，不阻断登录。
                apiSessionLog.error("login saveSession failed (fallback applied): \(error.localizedDescription, privacy: .public)")
            }
        }
        return response
    }

    func fetchMe() async throws -> HGAuthMeResponse {
        try await request(path: "/api/auth/me")
    }

    func logout() async throws {
        do {
            let _: HGOKResponse = try await request(method: "POST", path: "/api/auth/logout")
            await KeychainStore.shared.clearSession(baseURL: baseURL)
        } catch {
            await KeychainStore.shared.clearSession(baseURL: baseURL)
            throw error
        }
    }

    /// 首次强制改密或登录用户自改凭据：需要提供新的用户名与密码。
    func updateCredentials(username: String, password: String) async throws -> HGCredentialsResponse {
        struct Body: Encodable {
            let username: String
            let password: String
        }
        let data = try encodeBody(Body(username: username, password: password))
        return try await request(method: "POST", path: "/api/auth/credentials", body: data)
    }

    func setupPassword(username: String, password: String) async throws -> HGCredentialsResponse {
        try await updateCredentials(username: username, password: password)
    }

    func changePassword(username: String, password: String) async throws -> HGCredentialsResponse {
        try await updateCredentials(username: username, password: password)
    }

    // MARK: - Public / Diagnostics

    func fetchHealth() async throws -> HGHealth {
        try await request(path: "/health")
    }

    func fetchAPIKey() async throws -> HGAPIKeyInfo {
        try await request(path: "/api-key")
    }

    func reportClientEvent(name: String, data: HGJSONValue? = nil) async throws -> HGOKResponse {
        struct Body: Encodable {
            let name: String
            let data: HGJSONValue?
        }
        let body = try encodeBody(Body(name: name, data: data))
        return try await request(method: "POST", path: "/client-event", body: body)
    }

    // MARK: - Home / Lists / Search

    /// 首页聚合：推荐榜 + 今日最新（服务端无单独 /home 接口）。
    func fetchHome() async throws -> HGHomeData {
        async let recommended = fetchRank(board: .recommend, limit: 30)
        async let latest = fetchLatest(genre: .shortPlay, onlyToday: true, limit: 20)
        let (rankPage, latestPage) = try await (recommended, latest)
        return HGHomeData(
            recommended: rankPage.items,
            latest: latestPage.items,
            recommendName: HGRankBoard.recommend.displayName,
            latestName: HGGenre.shortPlay.displayName,
            latestMode: "今日上新"
        )
    }

    func fetchRank(board: HGRankBoard = .recommend, limit: Int = 30,
                   offset: Int = 0, refresh: Bool = false) async throws -> HGListPage<HGDrama> {
        var query = [
            URLQueryItem(name: "board", value: board.rawValue),
            URLQueryItem(name: "limit", value: String(limit)),
        ]
        if offset > 0 {
            query.append(URLQueryItem(name: "offset", value: String(offset)))
        }
        if refresh {
            query.append(URLQueryItem(name: "refresh", value: "true"))
        }
        let page: HGListPage<HGDrama> = try await request(path: "/rank", query: query)
        return page.withFallbackOffset(offset)
    }

    /// 与 `fetchRank` 等价，供榜单语义调用。
    func fetchRankings(board: HGRankBoard = .recommend, limit: Int = 30,
                       offset: Int = 0, refresh: Bool = false) async throws -> HGListPage<HGDrama> {
        try await fetchRank(board: board, limit: limit, offset: offset, refresh: refresh)
    }

    func fetchLatest(genre: HGGenre = .shortPlay, onlyToday: Bool = true, limit: Int = 60,
                     offset: Int = 0, seen: [String] = [], refresh: Bool = false) async throws -> HGListPage<HGDrama> {
        var query = [
            URLQueryItem(name: "genre", value: genre.rawValue),
            URLQueryItem(name: "only_today", value: onlyToday ? "true" : "false"),
            URLQueryItem(name: "limit", value: String(limit)),
        ]
        if offset > 0 {
            query.append(URLQueryItem(name: "offset", value: String(offset)))
        }
        if !seen.isEmpty {
            query.append(URLQueryItem(name: "seen", value: seen.joined(separator: ",")))
        }
        if refresh {
            query.append(URLQueryItem(name: "refresh", value: "true"))
        }
        let page: HGListPage<HGDrama> = try await request(path: "/latest", query: query)
        return page.withFallbackOffset(offset)
    }

    func fetchFilters(genre: HGGenre = .shortPlay) async throws -> HGFiltersResponse {
        try await request(path: "/filters", query: [URLQueryItem(name: "genre", value: genre.rawValue)])
    }

    /// 兼容别名：筛选面板接口。
    func fetchCategories(genre: HGGenre = .shortPlay) async throws -> HGFiltersResponse {
        try await fetchFilters(genre: genre)
    }

    func browse(genre: HGGenre = .shortPlay, theme: [String] = [], setting: [String] = [],
                background: [String] = [], sort: String = "online_time",
                gender: String? = nil, days: String? = nil, status: String? = nil,
                limit: Int = 60, offset: Int = 0, seen: [String] = []) async throws -> HGListPage<HGDrama> {
        var query = [
            URLQueryItem(name: "genre", value: genre.rawValue),
            URLQueryItem(name: "sort", value: sort),
            URLQueryItem(name: "limit", value: String(limit)),
        ]
        if !theme.isEmpty {
            query.append(URLQueryItem(name: "theme", value: theme.joined(separator: ",")))
        }
        if !setting.isEmpty {
            query.append(URLQueryItem(name: "setting", value: setting.joined(separator: ",")))
        }
        if !background.isEmpty {
            query.append(URLQueryItem(name: "background", value: background.joined(separator: ",")))
        }
        if let gender = gender, !gender.isEmpty {
            query.append(URLQueryItem(name: "gender", value: gender))
        }
        if let days = days, !days.isEmpty {
            query.append(URLQueryItem(name: "days", value: days))
        }
        if let status = status, !status.isEmpty {
            query.append(URLQueryItem(name: "status", value: status))
        }
        if offset > 0 {
            query.append(URLQueryItem(name: "offset", value: String(offset)))
        }
        if !seen.isEmpty {
            query.append(URLQueryItem(name: "seen", value: seen.joined(separator: ",")))
        }
        let page: HGListPage<HGDrama> = try await request(path: "/browse", query: query)
        return page.withFallbackOffset(offset)
    }

    func browse(genre: HGGenre = .shortPlay, filter: HGSearchFilter,
                offset: Int = 0, seen: [String] = []) async throws -> HGListPage<HGDrama> {
        try await browse(
            genre: genre,
            theme: filter.theme,
            setting: filter.setting,
            background: filter.background,
            sort: filter.sort,
            gender: filter.gender,
            days: filter.days,
            status: filter.status,
            limit: filter.limit,
            offset: offset,
            seen: seen
        )
    }

    /// 搜索（offset 为已展示条数，与 /search 的 offset 一致）。
    func search(keyword: String, offset: Int = 0, limit: Int = 20) async throws -> HGSearchResult {
        var query = [
            URLQueryItem(name: "q", value: keyword),
            URLQueryItem(name: "limit", value: String(limit)),
        ]
        if offset > 0 {
            query.append(URLQueryItem(name: "offset", value: String(offset)))
        }
        let result: HGSearchResult = try await request(path: "/search", query: query)
        return result.withFallbackOffset(offset)
    }

    /// 搜索（page 从 0 开始；page * limit 作为 offset）。
    func search(keyword: String, page: Int, limit: Int = 20) async throws -> HGSearchResult {
        try await search(keyword: keyword, offset: max(0, page) * limit, limit: limit)
    }

    // MARK: - Drama Detail / Episodes / Seasons

    func fetchDramaDetail(id: String) async throws -> HGEpisodesResponse {
        try await request(path: "/episodes", query: [URLQueryItem(name: "series_id", value: id)])
    }

    func fetchEpisodes(seriesID: String) async throws -> HGEpisodesResponse {
        try await fetchDramaDetail(id: seriesID)
    }

    func fetchSeasons(seriesID: String, title: String? = nil,
                      copyright: String? = nil, anyCopyright: Bool = false) async throws -> HGSeasonsResponse {
        var query = [URLQueryItem(name: "series_id", value: seriesID)]
        if let title = title, !title.isEmpty {
            query.append(URLQueryItem(name: "title", value: title))
        }
        if let copyright = copyright, !copyright.isEmpty {
            query.append(URLQueryItem(name: "copyright", value: copyright))
        }
        if anyCopyright {
            query.append(URLQueryItem(name: "any", value: "1"))
        }
        return try await request(path: "/seasons", query: query)
    }

    // MARK: - Play / Stream

    /// /play 批量取播放信息（含上游直链、codec、playable 等诊断字段）。
    func fetchPlayResponse(seriesID: String, episodes: String = "all") async throws -> HGPlayResponse {
        try await request(path: "/play", query: [
            URLQueryItem(name: "series_id", value: seriesID),
            URLQueryItem(name: "ep", value: episodes),
        ])
    }

    /// 组合式播放信息：拉取剧集列表并定位目标集，生成 /stream 播放地址与下一集。
    ///
    /// - Parameter episodeIndex: 上游集号（从 1 起的 index，不是数组下标）；nil 表示第一集。
    func fetchPlayInfo(seriesID: String, episodeIndex: Int? = nil, quality: String = "best",
                       includeVideoInfo: Bool = false) async throws -> HGPlayInfo {
        let detail = try await fetchEpisodes(seriesID: seriesID)
        let episodes = detail.episodes
        guard !episodes.isEmpty else {
            throw APIError.server("该剧暂无剧集")
        }
        let selected: HGEpisode
        if let episodeIndex = episodeIndex,
           let hit = episodes.first(where: { $0.index == episodeIndex }) {
            selected = hit
        } else {
            selected = episodes[0]
        }
        let position = episodes.firstIndex(where: { $0.index == selected.index }) ?? 0
        let next = position + 1 < episodes.count ? episodes[position + 1] : nil
        let previous = position > 0 ? episodes[position - 1] : nil
        var videoInfo: HGVideoURLInfo?
        if includeVideoInfo, !selected.vid.isEmpty {
            videoInfo = try? await fetchVideoInfo(vid: selected.vid)
        }
        return HGPlayInfo(
            seriesID: seriesID,
            title: detail.meta.title,
            episodeIndex: selected.index,
            episode: selected,
            episodes: episodes,
            streamURL: streamURL(vid: selected.vid, quality: quality),
            quality: quality,
            videoInfo: videoInfo,
            nextEpisode: next,
            previousEpisode: previous
        )
    }

    func fetchVideoInfo(vid: String) async throws -> HGVideoURLInfo {
        try await request(path: "/video_url", query: [URLQueryItem(name: "vid", value: vid)])
    }

    /// 服务端 /stream 播放地址（按 vid）。
    func streamURL(vid: String, quality: String = "best", native: Bool = false) -> URL? {
        guard !vid.isEmpty else { return nil }
        var query = [URLQueryItem(name: "vid", value: vid)]
        if !quality.isEmpty && quality != "best" {
            query.append(URLQueryItem(name: "quality", value: quality))
        }
        if native {
            query.append(URLQueryItem(name: "native", value: "1"))
        }
        return buildURL(path: "/stream", query: query)
    }

    /// 服务端 /stream 播放地址（按 series_id + 集号，由服务端解析 vid）。
    func streamURL(seriesID: String, episode: Int, quality: String = "best",
                   native: Bool = false) -> URL? {
        guard !seriesID.isEmpty else { return nil }
        var query = [
            URLQueryItem(name: "series_id", value: seriesID),
            URLQueryItem(name: "ep", value: String(episode)),
        ]
        if !quality.isEmpty && quality != "best" {
            query.append(URLQueryItem(name: "quality", value: quality))
        }
        if native {
            query.append(URLQueryItem(name: "native", value: "1"))
        }
        return buildURL(path: "/stream", query: query)
    }

    /// 供 AVPlayer PlaybackItem.headers 使用的请求头（Cookie / Referer / UA）。
    ///
    /// 服务端 /stream 通过 hg_session Cookie 或 Bearer 鉴权，支持 Range 206；
    /// 不依赖 Referer/UA 做校验，但一并提供以兼容反代与上游探测。
    func streamHeaders(for url: URL) -> [String: String] {
        var headers: [String: String] = [:]
        let cookies = HTTPCookieStorage.shared.cookies(for: url) ?? []
        let cookiePairs = cookies
            .filter { $0.name == KeychainStore.sessionCookieName }
            .map { "\($0.name)=\($0.value)" }
        if !cookiePairs.isEmpty {
            headers["Cookie"] = cookiePairs.joined(separator: "; ")
        }
        headers["User-Agent"] = Self.streamUserAgent
        headers["Referer"] = baseURL.absoluteString.hasSuffix("/")
            ? baseURL.absoluteString
            : baseURL.absoluteString + "/"
        headers["Accept"] = "*/*"
        return headers
    }

    func prewarm(vid: String, quality: String = "best", native: Bool = false) async throws -> HGPrewarmResponse {
        var query = [URLQueryItem(name: "vid", value: vid)]
        if !quality.isEmpty && quality != "best" {
            query.append(URLQueryItem(name: "quality", value: quality))
        }
        if native {
            query.append(URLQueryItem(name: "native", value: "1"))
        }
        return try await request(path: "/prewarm", query: query)
    }

    func startTranscode(vid: String) async throws -> HGTranscodeResponse {
        struct Body: Encodable { let vid: String }
        let body = try encodeBody(Body(vid: vid))
        return try await request(method: "POST", path: "/transcode/start", body: body)
    }

    func fetchTranscodeStatus(vid: String) async throws -> HGTranscodeResponse {
        try await request(path: "/transcode/status", query: [URLQueryItem(name: "vid", value: vid)])
    }

    func reportMetrics(seriesIDs: [String], batchSize: Int? = nil) async throws -> HGMetricsResponse {
        struct Body: Encodable {
            let series_ids: [String]
            let batch_size: Int?
        }
        let body = try encodeBody(Body(series_ids: seriesIDs, batch_size: batchSize))
        return try await request(method: "POST", path: "/metrics/batch", body: body)
    }

    // MARK: - Image / Share

    /// 通过服务端 /img 代理拉取图片字节（处理 HEIC 与域名白名单）。
    func fetchImageData(urlString: String) async throws -> Data {
        try await perform(
            method: "GET",
            path: "/img",
            query: [URLQueryItem(name: "url", value: urlString)],
            body: nil,
            headers: [:]
        )
    }

    func imageProxyURL(for urlString: String) -> URL? {
        HGURL.imageProxyURL(for: urlString, baseURL: baseURL)
    }

    func resolveShare(text: String) async throws -> HGShareResult {
        struct Body: Encodable { let text: String }
        let body = try encodeBody(Body(text: text))
        return try await request(method: "POST", path: "/share/resolve", body: body)
    }

    // MARK: - Downloads

    func fetchDownloadTask(id: String) async throws -> HGDownloadTask {
        let response: HGDownloadTaskResponse = try await request(
            path: "/download/task",
            query: [URLQueryItem(name: "id", value: id)]
        )
        return response.task
    }

    func createDownload(seriesID: String, start: Int? = nil, end: Int? = nil) async throws -> HGDownloadTask {
        struct Body: Encodable {
            let series_id: String
            let start: Int?
            let end: Int?
        }
        let body = try encodeBody(Body(series_id: seriesID, start: start, end: end))
        let response: HGDownloadTaskResponse = try await request(method: "POST", path: "/download/task", body: body)
        return response.task
    }

    func retryDownloadTask(id: String, indexes: [Int]? = nil) async throws -> HGDownloadTask {
        struct Body: Encodable {
            let id: String
            let indexes: [Int]?
        }
        let body = try encodeBody(Body(id: id, indexes: indexes))
        let response: HGDownloadTaskResponse = try await request(method: "POST", path: "/download/task/retry", body: body)
        return response.task
    }

    // MARK: - Emby

    func fetchEmbyStatus(seriesID: String? = nil) async throws -> HGEmbyStatus {
        var query: [URLQueryItem] = []
        if let seriesID = seriesID, !seriesID.isEmpty {
            query.append(URLQueryItem(name: "series_id", value: seriesID))
        }
        return try await request(path: "/api/emby/status", query: query)
    }

    func fetchEmbySeasons(seriesID: String) async throws -> HGEmbySeasonsResponse {
        try await request(path: "/api/emby/seasons", query: [URLQueryItem(name: "series_id", value: seriesID)])
    }

    /// 一键/批量整剧入库：单个 id 走 series_id，多个 id 走 series_ids。
    func embyImport(ids: [String], titles: [String: String]? = nil) async throws -> HGEmbyAddResponse {
        struct Body: Encodable {
            let series_id: String?
            let series_ids: [String]?
            let title: String?
            let titles: [String: String]?
        }
        let cleaned = ids
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !cleaned.isEmpty else {
            throw APIError.server("缺少 series_id")
        }
        let body: Data
        if cleaned.count == 1 {
            let sid = cleaned[0]
            body = try encodeBody(Body(
                series_id: sid,
                series_ids: nil,
                title: titles?[sid],
                titles: titles
            ))
        } else {
            body = try encodeBody(Body(
                series_id: nil,
                series_ids: cleaned,
                title: nil,
                titles: titles
            ))
        }
        return try await request(method: "POST", path: "/api/emby/add", body: body)
    }

    func embyAdd(seriesID: String, title: String = "") async throws -> HGEmbyAddResponse {
        let titles: [String: String]? = title.isEmpty ? nil : [seriesID: title]
        return try await embyImport(ids: [seriesID], titles: titles)
    }

    func embySync(seriesID: String) async throws -> HGEmbySyncResponse {
        struct Body: Encodable { let series_id: String }
        let body = try encodeBody(Body(series_id: seriesID))
        return try await request(method: "POST", path: "/api/emby/sync", body: body)
    }

    func embySync(seriesIDs: [String]) async throws -> HGEmbySyncResponse {
        struct Body: Encodable { let series_ids: [String] }
        let body = try encodeBody(Body(series_ids: seriesIDs))
        return try await request(method: "POST", path: "/api/emby/sync", body: body)
    }

    func embySyncAll(force: Bool = true) async throws -> HGEmbySyncResponse {
        struct Body: Encodable { let force: Bool }
        let body = try encodeBody(Body(force: force))
        return try await request(method: "POST", path: "/api/emby/sync", body: body)
    }

    /// 触发全部同步（force=true 强制；false 只检查未完结）。
    func triggerEmbySync(force: Bool = true) async throws -> HGEmbySyncResponse {
        try await embySyncAll(force: force)
    }

    func retryEmbyTask(id: String) async throws -> HGEmbySyncResponse {
        try await request(method: "POST", path: "/api/emby/tasks/\(id)/retry")
    }

    func removeEmbySeries(seriesID: String, deleteFiles: Bool = false) async throws -> HGEmbySyncResponse {
        try await request(
            method: "DELETE",
            path: "/api/emby/series/\(seriesID)",
            query: [URLQueryItem(name: "delete", value: deleteFiles ? "1" : "0")]
        )
    }

    // MARK: - Admin Users

    func fetchUsers(query: String = "") async throws -> HGUsersResponse {
        var items: [URLQueryItem] = []
        if !query.isEmpty {
            items.append(URLQueryItem(name: "q", value: query))
        }
        return try await request(path: "/api/admin/users", query: items)
    }

    func createUser(username: String, password: String, role: String = "user") async throws -> HGUserResponse {
        struct Body: Encodable {
            let username: String
            let password: String
            let role: String
        }
        let body = try encodeBody(Body(username: username, password: password, role: role))
        return try await request(method: "POST", path: "/api/admin/users", body: body)
    }

    func updateUser(id: String, role: String? = nil, enabled: Bool? = nil,
                    username: String? = nil, password: String? = nil) async throws -> HGUserResponse {
        struct Body: Encodable {
            let role: String?
            let enabled: Bool?
            let username: String?
            let password: String?
        }
        let body = try encodeBody(Body(role: role, enabled: enabled, username: username, password: password))
        return try await request(method: "PATCH", path: "/api/admin/users/\(id)", body: body)
    }

    func deleteUser(id: String) async throws -> HGDeleteUserResponse {
        try await request(method: "DELETE", path: "/api/admin/users/\(id)")
    }

    // MARK: - Admin Token Endpoints

    func fetchStats(adminToken: String) async throws -> HGStatsResponse {
        try await request(path: "/stats", headers: ["x-admin-token": adminToken])
    }

    func fetchKeys(adminToken: String) async throws -> HGKeysResponse {
        try await request(path: "/admin/keys", headers: ["x-admin-token": adminToken])
    }

    func generateKey(note: String, adminToken: String) async throws -> HGKeyGenerateResponse {
        try await request(
            path: "/admin/keys",
            query: [URLQueryItem(name: "note", value: note)],
            headers: ["x-admin-token": adminToken]
        )
    }

    func revokeKey(_ key: String, enable: Bool, adminToken: String) async throws -> HGOKResponse {
        try await request(
            method: "POST",
            path: "/admin/keys/revoke",
            query: [
                URLQueryItem(name: "key", value: key),
                URLQueryItem(name: "enable", value: enable ? "true" : "false"),
            ],
            headers: ["x-admin-token": adminToken]
        )
    }

    func deleteKey(_ key: String, adminToken: String) async throws -> HGOKResponse {
        try await request(
            method: "DELETE",
            path: "/admin/keys",
            query: [URLQueryItem(name: "key", value: key)],
            headers: ["x-admin-token": adminToken]
        )
    }
}

# 果壳剧场 iOS Core 数据层 API 契约

> 适用分支：`feat/ios-core`（基于 `feat/hongguo-ui` 9645c5c）。
> 模块位置：`ios/Sources/Core/`，测试：`ios/Tests/CoreTests/`。
> 部署目标 iOS 17.0，`SWIFT_VERSION 5.0`，`SWIFT_STRICT_CONCURRENCY: minimal`，零第三方依赖，URLSession async/await。

## 1. 服务端地址与总体约定

- 默认 Base URL：`https://hg.kkgy.cc:2025`
- 所有 JSON 响应字段为 `snake_case`；Core 模型用显式 `CodingKeys` 映射，`JSONDecoder` 使用默认 key 策略（不使用 `convertFromSnakeCase`，避免与 `series_id` 等显式 key 冲突）。
- 错误响应：`{ "detail": "错误文案", "code": "可选错误码" }`；HTTP 状态码 400/401/403/404/405/409/415/429/502/503 等。
- 429 限流：响应带 `Retry-After: 60`；元数据接口默认按账号 120 次/分钟；`/img`、`/stream`、`/prewarm`、`/client-event`、`/metrics/batch`、`/download/task`、`/transcode/status` 不计入该限额。
- 封面等图片建议走 `/img?url=<encoded>` 代理（处理 HEIC 与域名白名单：`fqnovelpic.com`、`byteimg.com`、`qznovelvod.com`、`douyinpic.com`、`pstatp.com`），该接口需要登录态。

## 2. 鉴权流程

### 2.1 登录 / 会话

1. `POST /api/auth/login`，Body `{ "username": "...", "password": "..." }`。
2. 成功返回：
   ```json
   {
     "ok": true,
     "token": "<64位hex>",
     "expires_at": 1767225600,
     "user": { "id": "...", "username": "...", "role": "admin|user", "enabled": true, "must_reset": false, "created_at": "...", "updated_at": "...", "last_login_at": "..." },
     "must_reset_credentials": false
   }
   ```
3. 同时响应 `Set-Cookie: hg_session=<token>; Path=/; HttpOnly; SameSite=Lax; Max-Age=<秒>; Secure`（HTTPS 反代下带 `Secure`）。
4. 后续鉴权二选一（服务端 `core/auth.js` 优先 Bearer，其次 Cookie）：
   - Cookie：`hg_session=<token>`
   - 请求头：`Authorization: Bearer <token>`
5. 登录失败：401 `{detail:"用户名或密码错误"}`；连续失败限流 429，带 `Retry-After`。
6. 默认首次启动账号 `admin / admin`，`must_reset=true`：登录返回 `must_reset_credentials: true`，此时数据接口返回 403 `{detail:"首次使用必须重新设置账号和密码", code:"MUST_CHANGE_CREDENTIALS"}`；需调用 `POST /api/auth/credentials` 设置**新的用户名和新密码**（不能沿用原用户名/原密码，用户名至少 2 字符、密码至少 6 位）。

### 2.2 未登录 / 会话过期行为

- `/api/*` 与数据接口（`/search`、`/rank`、`/latest`、`/filters`、`/browse`、`/episodes`、`/seasons`、`/play`、`/stream`、`/video_url`、`/img`、`/share/resolve`、`/download/task` 等）：返回 **401 JSON** `{detail:"未登录或会话已过期，请先登录", code:"UNAUTHENTICATED"}`。
- 非数据 GET 页面（如 `/`、`/emby`、`/admin/users`）：302 到 `/login`；`must_reset` 用户 302 到 `/setup`。
- 管理员专属：非 admin 调用 `/api/emby/*`、`/api/admin/users*` 返回 403 `{detail:"需要管理员权限"}`；访问 `/emby`、`/admin/users` 页面 302 到 `/`。
- `POST /api/auth/login`、`GET /login`、`GET /setup`、`GET /health`、`GET /v/<token>/<vid>.mp4` 免登录。

### 2.3 Core 的鉴权实现

- `KeychainStore`（actor，Security 框架）保存 token 与 Cookie 元信息（`kSecClassGenericPassword`，`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`），**不保存密码**；登录成功或启动时把 `hg_session` 写入 `HTTPCookieStorage.shared`。
- `APIClient` 的 `URLSession` 配置：`httpCookieStorage = .shared`、`httpCookieAcceptPolicy = .always`、`httpShouldSetCookies = true`、`requestCachePolicy = .reloadIgnoringLocalCacheData`、`timeoutIntervalForRequest = 30`、`timeoutIntervalForResource = 120`；每次请求附带 `Authorization: Bearer <token>`（若 Keychain 有 token）。
- 自定义 `URLSessionTaskDelegate` 拦截 302 到 `/login` 或 `/setup`（不跟随跳转），收到 401 或该重定向时抛出 `APIError.unauthorized`，清理 Keychain/Cookie 并发出 `Notification.Name.hgAPIUnauthorized`；`SessionStore` 监听后自动切到 `loggedOut`。
- 视频流请求头由 `APIClient.streamHeaders(for:)` 生成（`Cookie`、`Referer`、`User-Agent`、`Accept`）。

## 3. 接口总表

### 3.1 认证 / 账号

| 方法 | 路径 | 参数 | 返回 / 说明 |
|---|---|---|---|
| POST | `/api/auth/login` | Body `{username,password}` | `HGLoginResponse`；设置 Cookie，返回 token、expires_at、user、must_reset_credentials |
| GET | `/api/auth/me` | - | `HGAuthMeResponse` `{ok,user,must_reset_credentials}` |
| POST | `/api/auth/logout` | - | `{ok:true}`；吊销当前会话并清 Cookie |
| POST | `/api/auth/credentials` | Body `{username,password}`（兼容 `new_username/new_password`） | `HGCredentialsResponse` `{ok,user,must_reset_credentials:false}`；其他设备旧会话失效，当前会话保留 |
| GET | `/api/admin/users?q=` | `q` 搜索词（管理员） | `{ok,users:[HGUser]}` |
| POST | `/api/admin/users` | Body `{username,password,role:"user"|"admin"}`（管理员） | `{ok,user}` |
| PATCH | `/api/admin/users/:id` | Body `{role?,enabled?,username?,password?}`（管理员） | `{ok,user}`；改密码会吊销该用户其他会话 |
| DELETE | `/api/admin/users/:id` | -（管理员） | `{ok,removed,id,username}`；不能删除自己/最后一个管理员 |

### 3.2 公共 / 诊断

| 方法 | 路径 | 参数 | 返回 / 说明 |
|---|---|---|---|
| GET | `/health` | 免登录 | `{ok,uptime_s,sign_backends,playback,client_events,api_host}`；`playback` 结构开放，Core 用 `HGJSONValue` 承载 |
| POST | `/client-event` | Body `{name,data?}` | `{ok:true}`；服务端环形缓冲，供 `/health` 取证 |
| GET | `/api-key` | 需登录（旧版兼容） | `{api_key,note,rate_per_min}`；不再作为登录凭证 |
| GET | `/stats` | `x-admin-token` 或 `?admin_token=` | 管理口令专属，非会话管理员；`{uptime_s,requests,errors,risk,auth_fail,cache_backend,sign_backends,enabled_keys}` |
| GET/POST/DELETE | `/admin/keys`、`POST /admin/keys/revoke` | `x-admin-token`；`note`、`key`、`enable` | 管理口令专属链路密钥管理 |

### 3.3 内容列表 / 搜索 / 筛选

| 方法 | 路径 | 参数 | 返回 / 说明 |
|---|---|---|---|
| GET | `/rank` | `board=recommend|hot|new`（默认 recommend）、`limit`（默认 30）、`offset`、`refresh=true` | `{board,name,items:[HGDrama],count?,has_more?,next_offset?}`；`offset=0` 首屏不返回 `has_more/next_offset`（Core 以 `offset+items.count` 兜底，非空视为还有更多） |
| GET | `/latest` | `genre=short_play|comic_series|ai_series`、`only_today=true|false`（默认 true）、`limit`（默认 120）、`offset`、`seen=id1,id2`、`refresh=true` | `{genre,name,mode,only_today,count,items,has_more?,next_offset?}`；`offset>0` 或带 `seen` 走分页；上游靠 `seen` 去重 |
| GET | `/filters` | `genre` | `{genre,name,rows:[{type,row_name,selection_type,items:[{id,name}]}]}` |
| GET | `/browse` | `genre`、`theme`、`setting`、`background`、`sort`（`online_time`/`hot_score`/`hot_collect` 或中文）、`gender`（`男频`/`女频`/`1`/`0`）、`days`（`7`/`14`/`30`/`90`）、`status`、`limit`、`offset`、`seen` | `{genre,name,count,items:[HGDrama],has_more?,next_offset?}`；每个 item 额外带 `stream_url`、`episodes_url` 相对路径；多值用逗号分隔 |
| GET | `/search` 或 `/search/page` | `q`（必填）、`offset`（已展示条数，默认 0）、`limit`（默认 20，最大 40） | `{query,count,results:[HGDrama],has_more,next_offset}` |
| POST | `/metrics/batch` | Body `{series_ids:[...]}`（或 `series_id`，最多 200 个）、`batch_size` | `{count,items:[HGDramaDetail],failed:[{series_id,error}]}` |

> 无单独 `/home` 接口：首页由 `/rank?board=recommend` + `/latest?genre=short_play&only_today=true` 组合，Core 提供 `fetchHome()` 聚合。

### 3.4 剧集详情 / 其他季 / 播放 / 流

| 方法 | 路径 | 参数 | 返回 / 说明 |
|---|---|---|---|
| GET | `/episodes` | `series_id` | `{meta:HGDramaDetail, episodes:[HGEpisode]}`；`meta.status` 为「完结」/「连载中」，`meta.category` 为数组，`meta.celebrities` 为 `[{演员,角色,头像,简介}]`；episodes 已按 `index` 升序 |
| GET | `/seasons` | `series_id`、`title?`、`copyright?`、`any=1` | `{series_id,series_title,base_title,season,copyright,seasons:[{series_id,title,cover,episode_cnt,copyright,season,score}]}`；`any=1` 不限制作方 |
| GET | `/play` | `series_id`、`ep=1-10|all|1` | `{series_id,title,note,episodes:[{index,vid,title,duration,encrypted_url,backup?,size,definition,url_is_http,codec,playable,stream_url}]}`；`encrypted_url` 是上游直链（诊断用），实际播放用 `stream_url` |
| GET | `/video_url` | `vid` | `{vid,url,size,definition,codec,playable,detail?}`；`playable=false` 通常表示仅 ByteVC2/VVC，可走转码兜底 |
| GET | `/stream` | `vid` 或 `series_id`+`ep`（默认 1）；`quality`（默认 `best`，也支持 `1080p` 等）；`native=1`（原生播放器允许 VVC/原片源）；`norotate=1`（诊断） | **视频流本身**：`video/mp4`，支持 `Range` 请求返回 206 + `Content-Range`/`Accept-Ranges`；需要 Cookie/Bearer 鉴权；无 m3u8/HLS 接口。仅 BVC2 时返回 415 `{detail, code:"BVC2_ONLY"}` |
| GET | `/prewarm` | `vid`、`quality`、`native=1` | `{ok:true,vid,state:"cached"|"warming"|"failed"}`；后台解密预热，不阻塞 |
| POST | `/transcode/start` | Body `{vid}` | `{ok:true,vid,state:"transcoding"|"done"}`；无 ffmpeg 时 503 `{detail, code:"NO_FFMPEG"}` |
| GET | `/transcode/status` | `vid` | `{vid,state:"idle"|"transcoding"|"done"|"failed",error?}` |
| GET | `/img` | `url`（编码后的上游图片 URL） | 图片字节（`image/jpeg` 等），白名单域名；HEIC 转 JPEG；需登录 |
| GET/POST | `/share/resolve` | GET `text`/`url`/`link`/`q`；POST Body `{text}` | `{ok,share_url,landing_url,redirects,page_type,content_type,series_id,title,cover,intro,episode_cnt,episode:{index,vid,total}|null,meta,candidates,copyright,matched_by,verified,episodes_url}` |

### 3.5 下载任务（服务端落盘）

| 方法 | 路径 | 参数 | 返回 / 说明 |
|---|---|---|---|
| POST | `/download/task` | Body `{series_id,start?,end?}` | `{ok:true,task:HGDownloadTask}`；同剧已有运行中任务时复用并 `reused=true`；单集下载用 `start=end=集号` |
| GET | `/download/task?id=` | `id` | `{ok:true,task:HGDownloadTask}`；任务仅内存保存，重启后 404 `任务不存在或已过期` |
| POST | `/download/task/retry` | Body `{id,indexes?:[集号]}` | `{ok:true,task}`；在原任务上重试失败集，每集最多手动重试 `max_retries`（3）次 |
| GET | `/download` | - | **已移除**，固定 404（提示改用 POST `/download/task`） |

`HGDownloadTask` 字段：`id, series_id, title, dir, total, done, failed:[{index,error,retries}], max_retries, status("running"|"done"|"failed"), error, reused, started_at(ms), finished_at(ms)`。**没有任务列表接口**，App 需在本地记录自己创建的任务 id 再轮询（建议运行中 1.5s 一次）。

### 3.6 Emby 入库 / 队列管理（仅 admin）

| 方法 | 路径 | 参数 | 返回 / 说明 |
|---|---|---|---|
| GET | `/api/emby/seasons?series_id=` | `series_id` | `{ok,series_id,base_title,copyright,season,seasons:[{series_id,title,season,episode_cnt,copyright,cover,current,tracked}]}` |
| GET | `/api/emby/status?series_id=` | `series_id?` | `{ok,library_dir,quality,stream_base_url,emby_notify_enabled,sync_interval_min,tracked:[HGEmbyLibraryEntry],tasks:[HGEmbyTask],recent_play_errors:[{at,vid,status,detail,code}],last_sync_at,last_emby_notify:{at,ok,status,error}|null,current_task_id,queue_ids:[id],queued_count,series?:{series_id,tracked,entry,active_task,last_task}}` |
| POST | `/api/emby/add` | Body `{series_id,title?}` 或 `{series_ids:[...],titles?:{id:title}}`（兼容 `season_ids`）；一次最多 60 部 | 入队异步 `add_show` 整剧入库任务，立即返回 `{ok,skipped?,skipped_ids?,task?,queued?,message?}`；已入库的 id 进 `skipped_ids`，全部已入库时 `skipped:true, task:null` |
| POST | `/api/emby/sync` | `{series_id}` 单季；`{series_ids:[...]}` 批量；`{force:true|false}` 全部（默认 force=true；false 只检查未完结） | 单季/全部：`{ok,task,queued?}`；批量：`{ok,results:[{series_id,ok,task?,queued?,error?}]}` |
| POST | `/api/emby/tasks/:id/retry` | - | 重试失败任务，返回 `{ok,task,...}` |
| DELETE | `/api/emby/series/:id?delete=1|0` | `delete=1` 同时删库文件 | 移除已入库记录/文件，返回 `{ok,task,...}` |

`HGEmbyTask` 字段：`id, type(add_show|add|sync|sync_all|remove), series_id, series_ids, title, status(queued|running|done|failed), message, error, progress{total,done,written,phase?,seasons_total?,seasons_done?,episodes_total?,episodes_done?,current_season?,current_episodes_total?,current_episodes_done?}, force, delete_files, periodic, series_titles, created_by, created_at, updated_at, started_at, finished_at`。轮询建议：有活动任务 1.2s，空闲 8s。

> `/emby`、`/admin/users` 页面为服务端 HTML 管理页；iOS App 使用上述 JSON API 即可，无需 WebView。

## 4. Core 模块文件与模型

| 文件 | 内容 |
|---|---|
| `ios/Sources/Core/Models.swift` | `HGJSON`、`HGDecode`、`HGJSONValue`、`HGURL`、全部 Codable/Decodable 模型 |
| `ios/Sources/Core/APIClient.swift` | `APIError`、`APIClient`、所有接口封装、`streamHeaders(for:)` |
| `ios/Sources/Core/SessionStore.swift` | `@MainActor @Observable SessionStore`、`HGSessionState` |
| `ios/Sources/Core/KeychainStore.swift` | `KeychainStore` actor、`HGSavedSession`、`KeychainError` |

主要模型：
- `HGUser`、`HGLoginResponse`、`HGAuthMeResponse`、`HGCredentialsResponse`
- `HGDrama`（`seriesID`/`id`、`title`、`cover`/`coverURL`、`abstract`/`description`、`tags`、`category`、`episodeCount`、`score`、`status`、`playCount`、`copyright`、`vid`、`streamPath`/`streamURL`、`episodesPath`/`episodesURL` 等）
- `HGEpisode`、`HGDramaDetail`（`meta`）、`HGEpisodesResponse`
- `HGListPage<Item>`、`HGSearchResult`、`HGHomeData`、`HGFeedSection`、`HGSearchFilter`
- `HGFiltersResponse` / `HGFilterRow` / `HGFilterItem`
- `HGSeasonsResponse` / `HGSeasonOption`
- `HGPlayInfo`、`HGPlayResponse` / `HGPlayEpisode`、`HGVideoURLInfo`、`HGPrewarmResponse`、`HGTranscodeResponse`、`HGMetricsResponse`
- `HGShareResult` / `HGShareEpisode`
- `HGEmbyStatus`、`HGEmbyTask`、`HGEmbyTaskProgress`、`HGEmbyLibraryEntry`、`HGEmbySeasonOption`、`HGEmbySeasonsResponse`、`HGEmbyAddResponse`、`HGEmbySyncResponse` / `HGEmbySyncResult`、`HGEmbyPlayError`、`HGEmbyNotifyResult`、`HGEmbySeriesStatus`
- `HGDownloadTask` / `HGDownloadFailedItem` / `HGDownloadTaskResponse`
- `HGHealth` / `HGSignBackend`、`HGAPIKeyInfo`、`HGStatsResponse`、`HGKeysResponse` / `HGAPIKeyEntry` / `HGKeyGenerateResponse`
- 枚举：`HGRankBoard`、`HGGenre`、`HGSessionState`

容错约定：服务端可能返回 `score: ""` 或数字/字符串、`play_cnt` 为数字或字符串、`tags` 为数组或单字符串、`episode_cnt` 为数字或字符串、时间戳为空字符串等；`HGDecode` 提供统一容错解码，缺失字段使用合理默认值（空数组、空字符串、0、false）。`HGURL.resolve` 将 `/stream?vid=...` 等相对路径解析为 `https://hg.kkgy.cc:2025/...`；`HGURL.imageProxyURL` 对白名单图片域名生成 `/img?url=` 代理地址。

## 5. APIClient 方法签名

> 全部为 `internal`（同模块 `GuokeTheater` 内可用）；`static let shared`，默认 `baseURL = https://hg.kkgy.cc:2025`，可用 `init(baseURL:session:)` 注入测试地址/Session。

```swift
enum APIError: Error, LocalizedError, Equatable {
    case unauthorized
    case server(String)
    case decoding
    case network
    case invalidURL
}

final class APIClient {
    static let shared: APIClient
    static let defaultBaseURL: URL
    init(baseURL: URL = APIClient.defaultBaseURL, session: URLSession? = nil)

    // 通用
    func buildURL(path: String, query: [URLQueryItem] = []) -> URL?
    func request<T: Decodable>(method: String = "GET", path: String,
                               query: [URLQueryItem] = [], body: Data? = nil,
                               headers: [String: String] = [:]) async throws -> T

    // Auth
    func login(username: String, password: String) async throws -> HGLoginResponse
    func fetchMe() async throws -> HGAuthMeResponse
    func logout() async throws
    func updateCredentials(username: String, password: String) async throws -> HGCredentialsResponse
    func setupPassword(username: String, password: String) async throws -> HGCredentialsResponse
    func changePassword(username: String, password: String) async throws -> HGCredentialsResponse

    // 公共 / 诊断
    func fetchHealth() async throws -> HGHealth
    func fetchAPIKey() async throws -> HGAPIKeyInfo
    func reportClientEvent(name: String, data: HGJSONValue? = nil) async throws -> HGOKResponse

    // 首页 / 列表 / 搜索
    func fetchHome() async throws -> HGHomeData
    func fetchRank(board: HGRankBoard = .recommend, limit: Int = 30,
                   offset: Int = 0, refresh: Bool = false) async throws -> HGListPage<HGDrama>
    func fetchRankings(board: HGRankBoard = .recommend, limit: Int = 30,
                       offset: Int = 0, refresh: Bool = false) async throws -> HGListPage<HGDrama>
    func fetchLatest(genre: HGGenre = .shortPlay, onlyToday: Bool = true, limit: Int = 60,
                     offset: Int = 0, seen: [String] = [], refresh: Bool = false) async throws -> HGListPage<HGDrama>
    func fetchFilters(genre: HGGenre = .shortPlay) async throws -> HGFiltersResponse
    func fetchCategories(genre: HGGenre = .shortPlay) async throws -> HGFiltersResponse
    func browse(genre: HGGenre = .shortPlay, theme: [String] = [], setting: [String] = [],
                background: [String] = [], sort: String = "online_time",
                gender: String? = nil, days: String? = nil, status: String? = nil,
                limit: Int = 60, offset: Int = 0, seen: [String] = []) async throws -> HGListPage<HGDrama>
    func browse(genre: HGGenre = .shortPlay, filter: HGSearchFilter,
                offset: Int = 0, seen: [String] = []) async throws -> HGListPage<HGDrama>
    func search(keyword: String, offset: Int = 0, limit: Int = 20) async throws -> HGSearchResult
    func search(keyword: String, page: Int, limit: Int = 20) async throws -> HGSearchResult // page 从 0 开始

    // 详情 / 其他季
    func fetchDramaDetail(id: String) async throws -> HGEpisodesResponse
    func fetchEpisodes(seriesID: String) async throws -> HGEpisodesResponse
    func fetchSeasons(seriesID: String, title: String? = nil,
                      copyright: String? = nil, anyCopyright: Bool = false) async throws -> HGSeasonsResponse

    // 播放 / 流
    func fetchPlayResponse(seriesID: String, episodes: String = "all") async throws -> HGPlayResponse
    func fetchPlayInfo(seriesID: String, episodeIndex: Int? = nil, quality: String = "best",
                       includeVideoInfo: Bool = false) async throws -> HGPlayInfo
    func fetchVideoInfo(vid: String) async throws -> HGVideoURLInfo
    func streamURL(vid: String, quality: String = "best", native: Bool = false) -> URL?
    func streamURL(seriesID: String, episode: Int, quality: String = "best", native: Bool = false) -> URL?
    func streamHeaders(for url: URL) -> [String: String]
    func prewarm(vid: String, quality: String = "best", native: Bool = false) async throws -> HGPrewarmResponse
    func startTranscode(vid: String) async throws -> HGTranscodeResponse
    func fetchTranscodeStatus(vid: String) async throws -> HGTranscodeResponse
    func reportMetrics(seriesIDs: [String], batchSize: Int? = nil) async throws -> HGMetricsResponse

    // 图片 / 分享
    func fetchImageData(urlString: String) async throws -> Data
    func imageProxyURL(for urlString: String) -> URL?
    func resolveShare(text: String) async throws -> HGShareResult

    // 下载
    func fetchDownloadTask(id: String) async throws -> HGDownloadTask
    func createDownload(seriesID: String, start: Int? = nil, end: Int? = nil) async throws -> HGDownloadTask
    func retryDownloadTask(id: String, indexes: [Int]? = nil) async throws -> HGDownloadTask

    // Emby（仅 admin 会话）
    func fetchEmbyStatus(seriesID: String? = nil) async throws -> HGEmbyStatus
    func fetchEmbySeasons(seriesID: String) async throws -> HGEmbySeasonsResponse
    func embyImport(ids: [String], titles: [String: String]? = nil) async throws -> HGEmbyAddResponse
    func embyAdd(seriesID: String, title: String = "") async throws -> HGEmbyAddResponse
    func embySync(seriesID: String) async throws -> HGEmbySyncResponse
    func embySync(seriesIDs: [String]) async throws -> HGEmbySyncResponse
    func embySyncAll(force: Bool = true) async throws -> HGEmbySyncResponse
    func triggerEmbySync(force: Bool = true) async throws -> HGEmbySyncResponse
    func retryEmbyTask(id: String) async throws -> HGEmbySyncResponse
    func removeEmbySeries(seriesID: String, deleteFiles: Bool = false) async throws -> HGEmbySyncResponse

    // 账号管理（仅 admin 会话）
    func fetchUsers(query: String = "") async throws -> HGUsersResponse
    func createUser(username: String, password: String, role: String = "user") async throws -> HGUserResponse
    func updateUser(id: String, role: String? = nil, enabled: Bool? = nil,
                    username: String? = nil, password: String? = nil) async throws -> HGUserResponse
    func deleteUser(id: String) async throws -> HGDeleteUserResponse

    // 管理口令（ADMIN_TOKEN）接口
    func fetchStats(adminToken: String) async throws -> HGStatsResponse
    func fetchKeys(adminToken: String) async throws -> HGKeysResponse
    func generateKey(note: String, adminToken: String) async throws -> HGKeyGenerateResponse
    func revokeKey(_ key: String, enable: Bool, adminToken: String) async throws -> HGOKResponse
    func deleteKey(_ key: String, adminToken: String) async throws -> HGOKResponse
}
```

## 6. SessionStore 与 KeychainStore

```swift
enum HGSessionState: Equatable { case checking, loggedOut, loggedIn }

@MainActor @Observable
final class SessionStore {
    static let shared: SessionStore
    private(set) var user: HGUser?
    private(set) var state: HGSessionState   // 初始 .checking
    private(set) var needsCredentialSetup: Bool
    private(set) var lastError: String?
    var isAuthenticated: Bool
    var isAdmin: Bool
    var requiresCredentialSetup: Bool

    func bootstrap() async
    @discardableResult func login(username: String, password: String) async throws -> HGUser
    @discardableResult func setup(username: String, password: String) async throws -> HGUser
    @discardableResult func updateCredentials(username: String, password: String) async throws -> HGUser
    @discardableResult func changePassword(username: String, password: String) async throws -> HGUser
    @discardableResult func changePassword(newUsername: String, newPassword: String) async throws -> HGUser
    func logout() async
    @discardableResult func refreshUser() async throws -> HGUser
}
```

行为：
- `bootstrap()`：恢复 Keychain Cookie → `GET /api/auth/me`；401 清本地状态为 `loggedOut`；网络/其他错误也落到 `loggedOut`（保留 Keychain，便于重试），错误文案写入 `lastError`。
- `login` 成功后若 `must_reset_credentials=true`，`state` 仍为 `.loggedIn` 但 `needsCredentialSetup=true`；UI 应展示首次改密页并调用 `setup(username:password:)`。
- 任意 API 401/登录重定向会触发 `hgAPIUnauthorized` → SessionStore 自动 `markLoggedOut()`。
- `logout()` 调用 `POST /api/auth/logout`，无论成功失败都清理 Keychain/Cookie 与本地状态。
- `KeychainStore.shared` 为 actor：`saveSession(token:expiresAt:baseURL:)`、`loadToken()`、`loadSavedSession()`、`restoreCookies(into:baseURL:)`、`clearSession(into:baseURL:)`。

## 7. 主 App 集成示例

### 7.1 启动与登录

```swift
import SwiftUI

@main
struct GuokeTheaterApp: App {
    @State private var session = SessionStore.shared

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(session)
                .task { await session.bootstrap() }
        }
    }
}

struct RootView: View {
    @Environment(SessionStore.self) private var session

    var body: some View {
        switch session.state {
        case .checking:
            ProgressView("检查登录状态…")
        case .loggedOut:
            LoginView()
        case .loggedIn:
            if session.needsCredentialSetup {
                SetupCredentialsView()
            } else {
                HomeView()
            }
        }
    }
}

// 登录
func login(username: String, password: String) async {
    do {
        _ = try await SessionStore.shared.login(username: username, password: password)
        // 若 SessionStore.shared.needsCredentialSetup == true，跳转首次改密
    } catch APIError.unauthorized {
        // 用户名或密码错误
    } catch {
        // 展示 error.localizedDescription
    }
}

// 首次改密 / 自改凭据（必须换新用户名 + 新密码）
try await SessionStore.shared.setup(username: newName, password: newPassword)
// 退出
await SessionStore.shared.logout()
```

### 7.2 首页 / 列表 / 搜索 / 详情

```swift
let home = try await APIClient.shared.fetchHome()        // recommended + latest
let rank = try await APIClient.shared.fetchRank(board: .hot, limit: 30)
let more = try await APIClient.shared.fetchRank(board: .hot, limit: 30, offset: rank.nextOffset ?? 30)
let latest = try await APIClient.shared.fetchLatest(genre: .shortPlay, onlyToday: true, limit: 60)
let filters = try await APIClient.shared.fetchFilters(genre: .shortPlay)
let page = try await APIClient.shared.browse(genre: .shortPlay, theme: ["玄幻"], days: "7", sort: "hot_score")
let search = try await APIClient.shared.search(keyword: "总裁", page: 0)
let detail = try await APIClient.shared.fetchDramaDetail(id: "7500000000000000001")
let seasons = try await APIClient.shared.fetchSeasons(seriesID: sid, title: detail.meta.title,
                                                      copyright: detail.meta.copyright)
let share = try await APIClient.shared.resolveShare(text: "粘贴的红果分享文案或链接")
```

分页约定：`rank/latest/browse/search` 首屏可传 `offset: 0`；续页使用上一页 `nextOffset ?? 已加载条数`，`latest/browse` 建议同时回传已展示的 `seen`（最多最近 120 个 id）。搜索的 `page` 从 0 开始。

### 7.3 播放与视频流

```swift
let play = try await APIClient.shared.fetchPlayInfo(seriesID: sid, episodeIndex: 1, quality: "best")
if let url = play.streamURL {
    let headers = APIClient.shared.streamHeaders(for: url)
    // 交给播放器的 PlaybackItem.headers；URL 需带 Cookie（已由 HTTPCookieStorage 提供）
    // 示例：AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
}
// 预取下一集（可选）
if let next = play.nextEpisode, !next.vid.isEmpty {
    _ = try? await APIClient.shared.prewarm(vid: next.vid)
}
// 诊断 / BVC2 兜底
let info = try await APIClient.shared.fetchVideoInfo(vid: vid)
if info.playable == false {
    let start = try await APIClient.shared.startTranscode(vid: vid)
    // 轮询 fetchTranscodeStatus(vid:) 直到 done/failed，然后照常播放 streamURL
}
```

说明：
- `/stream` 返回的是服务端解密后的 MP4，支持 Range 拖动；没有 m3u8/HLS。
- 首次播放某集服务端可能需要整集下载解密，起播较慢；可用 `/prewarm` 预热下一集。
- VVC/ByteVC2 集在浏览器链路返回 415 `code=BVC2_ONLY`；原生播放器可尝试 `native=1` 原片源，或走 `/transcode/start`（需服务端 ffmpeg）转 H.264。
- 服务端 `/stream` 不校验 Referer/UA，但 `streamHeaders` 一并提供以兼容反代。

### 7.4 下载 / Emby

```swift
// 下载（服务端落盘，App 只轮询任务进度）
let task = try await APIClient.shared.createDownload(seriesID: sid, start: 1, end: 10)
let latestTask = try await APIClient.shared.fetchDownloadTask(id: task.id)
let retried = try await APIClient.shared.retryDownloadTask(id: task.id)

// Emby（仅 session.isAdmin）
if SessionStore.shared.isAdmin {
    let status = try await APIClient.shared.fetchEmbyStatus(seriesID: sid)
    let added = try await APIClient.shared.embyAdd(seriesID: sid, title: detail.meta.title)
    let batch = try await APIClient.shared.embyImport(ids: [sid1, sid2], titles: [sid1: "剧1", sid2: "剧2"])
    let sync = try await APIClient.shared.triggerEmbySync(force: true)
    _ = try await APIClient.shared.retryEmbyTask(id: failedTaskID)
    _ = try await APIClient.shared.removeEmbySeries(seriesID: sid, deleteFiles: false)
}
```

## 8. 未覆盖 / 限制 / 风险

1. **没有服务端历史/收藏 API**：Web 端历史 `hg_history` 与收藏 `hg_fav` 存在浏览器 `localStorage`，仅本地数据。Core 未封装（不臆造接口）；App 需自行用本地存储实现。
2. **没有下载任务列表接口**：只有 `GET /download/task?id=`；App 需本地保存任务 id。下载文件在服务端 `download/<剧名>/第N集.mp4`，没有列出/拉取成品文件的 JSON API；App 侧离线下载只能复用 `/stream`（支持 Range）自行实现。
3. **没有 `/home`、`/favorites`、`/history` 等聚合接口**：`fetchHome()` 由 `/rank` + `/latest` 组合。
4. **HTML 页面未封装**：`/login`、`/setup`、`/emby`、`/admin/users`、`/ui` 为服务端 HTML；App 使用对应 JSON API。`/emby` 管理页的展示逻辑（队列排序、统计卡等）需 App 基于 `/api/emby/status` 自行渲染。
5. **`/v/<token>/<vid>.mp4`** 是给 Emby 的免 Cookie 播放路由（token 在 `.strm` 路径中，48 位 hex），不是 App 登录播放接口；Core 未封装。
6. **`/stats` 与 `/admin/keys*`** 使用独立管理口令 `x-admin-token`（环境变量 `ADMIN_TOKEN` 或 `server/config/apikeys.json`），不是登录会话管理员权限；Core 仅提供带 `adminToken` 参数的方法，不持久化管理口令。
7. **`must_reset_credentials`**：此类会话调用数据接口会得到 403 `code=MUST_CHANGE_CREDENTIALS`；`SessionStore` 通过 `needsCredentialSetup` 暴露，UI 必须先完成 `/api/auth/credentials`。Core 将 403 映射为 `APIError.server(detail)`。
8. **401 自动登出**依赖 `APIClient` 发出的 `hgAPIUnauthorized` 通知；若直接使用 `APIClient` 而不使用 `SessionStore`，需自行监听该通知或处理 `APIError.unauthorized`。
9. **视频流请求头**：`streamHeaders(for:)` 从 `HTTPCookieStorage.shared` 读取 `hg_session` Cookie；正常经 `SessionStore.bootstrap()` 或 `APIClient.login()` 后已写入。若跳过二者，需先 `await KeychainStore.shared.restoreCookies()`。`streamHeaders` 为同步方法，不直接读 Keychain。
10. **ATS / 证书**：默认地址为 HTTPS 公网域名 `https://hg.kkgy.cc:2025`，使用系统默认信任链；若服务端更换证书/自签，需要另行配置（Core 不做证书固定）。
11. **限流**：默认 120 次/分钟元数据接口；批量刷新列表时注意缓存与节流。`/img`、`/stream` 等不计入该限额。
12. **分页语义**：`rank/latest/browse` 首屏不返回 `has_more/next_offset`，Core 以 `items.count > 0` 作为 `hasMore`、`offset + items.count` 作为 `nextOffset` 兜底；深度翻页时服务端需要从头抓取上游，耗时随页码增加。`latest/browse` 续页务必回传 `seen` 才能稳定去重。
13. **本地验证限制**：当前环境为 Linux 无 Xcode/Swift 工具链，Core 与测试仅做代码级检查，未在本地编译运行；云构建（Xcode 26.6 / iOS 17 SDK）时需将 `ios/Sources/Core` 纳入 App target、`ios/Tests/CoreTests` 纳入测试 target（测试文件使用 `@testable import GuokeTheater`，若拆为独立 Core 模块会自动回退 `@testable import Core`）。

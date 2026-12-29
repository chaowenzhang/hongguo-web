import XCTest
#if canImport(GuokeTheater)
@testable import GuokeTheater
#elseif canImport(Core)
@testable import Core
#endif

final class CoreModelsTests: XCTestCase {

    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try HGJSON.makeDecoder().decode(T.self, from: Data(json.utf8))
    }

    // MARK: - Auth

    func testDecodeUserAndLoginResponse() throws {
        let user = try decode(HGUser.self, """
        {
          "id": "a1b2c3d4e5f6",
          "username": "admin",
          "role": "admin",
          "enabled": true,
          "must_reset": true,
          "created_at": "2026-01-01T00:00:00.000Z",
          "updated_at": "2026-01-01T00:00:00.000Z",
          "last_login_at": ""
        }
        """)
        XCTAssertEqual(user.id, "a1b2c3d4e5f6")
        XCTAssertTrue(user.isAdmin)
        XCTAssertTrue(user.mustReset)
        XCTAssertTrue(user.enabled)

        let login = try decode(HGLoginResponse.self, """
        {
          "ok": true,
          "token": "abc123",
          "expires_at": 1767225600,
          "user": {
            "id": "u1",
            "username": "viewer",
            "role": "user",
            "enabled": true,
            "must_reset": false,
            "created_at": "",
            "updated_at": "",
            "last_login_at": ""
          },
          "must_reset_credentials": false
        }
        """)
        XCTAssertEqual(login.token, "abc123")
        XCTAssertEqual(login.expiresAt, 1767225600)
        XCTAssertFalse(login.mustResetCredentials)
        XCTAssertEqual(login.user.username, "viewer")
        XCTAssertFalse(login.user.isAdmin)
    }

    func testDecodeAuthMeToleratesMissingFields() throws {
        let me = try decode(HGAuthMeResponse.self, """
        { "ok": true, "user": { "id": "u1", "username": "admin" }, "must_reset_credentials": true }
        """)
        XCTAssertTrue(me.ok)
        XCTAssertTrue(me.mustResetCredentials)
        XCTAssertFalse(me.user.mustReset)
        XCTAssertTrue(me.user.enabled)
    }

    // MARK: - Drama / Episode

    func testDecodeRankDramaWithFlexibleTypes() throws {
        let page = try decode(HGListPage<HGDrama>.self, """
        {
          "board": "recommend",
          "name": "漫剧推荐榜",
          "count": 2,
          "items": [
            {
              "rank": 1,
              "series_id": "7500000000000000001",
              "title": "测试短剧",
              "episode_cnt": "80",
              "score": "",
              "play_cnt": "123456",
              "hot": "爆剧",
              "copyright": "测试制作方",
              "cover": "https://p3-sign.fqnovelpic.com/cover.heic",
              "tags": ["爆剧", "新剧"],
              "abstract": "一段简介"
            },
            {
              "series_id": 7500000000000000002,
              "title": "第二部",
              "episode_cnt": 60,
              "score": 9.2,
              "play_cnt": 999,
              "cover": "/cover/2.jpg",
              "tags": "单标签"
            }
          ],
          "has_more": true,
          "next_offset": 2
        }
        """)
        XCTAssertEqual(page.items.count, 2)
        XCTAssertTrue(page.hasMore)
        XCTAssertEqual(page.nextOffset, 2)
        XCTAssertEqual(page.items[0].id, "7500000000000000001")
        XCTAssertEqual(page.items[0].episodeCount, 80)
        XCTAssertNil(page.items[0].score)
        XCTAssertEqual(page.items[0].playCount, 123456)
        XCTAssertEqual(page.items[0].tags, ["爆剧", "新剧"])
        XCTAssertEqual(page.items[1].id, "7500000000000000002")
        XCTAssertEqual(page.items[1].score ?? 0, 9.2, accuracy: 0.001)
        XCTAssertEqual(page.items[1].tags, ["单标签"])
        XCTAssertEqual(page.items[1].coverURL?.absoluteString, "https://hg.kkgy.cc:2025/cover/2.jpg")
    }

    func testDecodeListPageDefaultsAndFallbackOffset() throws {
        let page = try decode(HGListPage<HGDrama>.self, """
        { "items": [ { "series_id": "1", "title": "A" } ] }
        """)
        XCTAssertEqual(page.count, 1)
        XCTAssertTrue(page.hasMore)
        XCTAssertNil(page.nextOffset)
        XCTAssertEqual(page.withFallbackOffset(30).nextOffset, 31)

        let empty = try decode(HGListPage<HGDrama>.self, """
        { "items": [], "has_more": false, "next_offset": 60 }
        """)
        XCTAssertFalse(empty.hasMore)
        XCTAssertEqual(empty.nextOffset, 60)
    }

    func testDecodeSearchResult() throws {
        let result = try decode(HGSearchResult.self, """
        {
          "query": "总裁",
          "count": 1,
          "results": [
            {
              "series_id": "123",
              "title": "总裁的替身",
              "episode_cnt": 100,
              "score": 9.8,
              "play_cnt": 1000,
              "cover": "https://p6.byteimg.com/x.jpg",
              "tags": ["热播"],
              "abstract": "简介",
              "vid": "9988"
            }
          ],
          "has_more": true,
          "next_offset": 20
        }
        """)
        XCTAssertEqual(result.query, "总裁")
        XCTAssertEqual(result.items.first?.title, "总裁的替身")
        XCTAssertEqual(result.items.first?.vid, "9988")
        XCTAssertEqual(result.nextOffset, 20)
        XCTAssertTrue(result.hasMore)
    }

    func testDecodeEpisodesResponse() throws {
        let response = try decode(HGEpisodesResponse.self, """
        {
          "meta": {
            "series_id": "123",
            "title": "测试短剧",
            "abstract": "剧情简介",
            "copyright": "制作方",
            "episode_cnt": 2,
            "status": "连载中",
            "play_cnt": 5000,
            "followed_cnt": 12,
            "create_time": 1700000000,
            "cover": "https://p3.douyinpic.com/a.jpg",
            "category": ["都市", "逆袭"],
            "tags": ["爆剧"],
            "celebrities": [
              { "演员": "张三", "角色": "男主", "头像": "https://x/a.jpg", "简介": "演员" }
            ]
          },
          "episodes": [
            { "index": 2, "vid": "v2", "title": "第二集", "duration": 120, "cover": "", "comment_count": 3, "digged_count": 4 },
            { "index": 1, "vid": "v1", "title": "第一集", "duration": 110 }
          ]
        }
        """)
        XCTAssertEqual(response.meta.title, "测试短剧")
        XCTAssertEqual(response.meta.categories, ["都市", "逆袭"])
        XCTAssertEqual(response.meta.celebrities.first?["演员"], "张三")
        XCTAssertEqual(response.episodes.count, 2)
        XCTAssertEqual(response.episodes[0].index, 2)
        XCTAssertEqual(response.episodes[0].vid, "v2")
        XCTAssertEqual(response.episodes[1].commentCount, 0)
    }

    // MARK: - Filters / Seasons / Play

    func testDecodeFiltersAndSeasons() throws {
        let filters = try decode(HGFiltersResponse.self, """
        {
          "genre": "short_play",
          "name": "短剧",
          "rows": [
            {
              "type": "theme",
              "row_name": "主题",
              "selection_type": "multi",
              "items": [
                { "id": "cate_7", "name": "玄幻" },
                { "id": 123, "name": "都市" }
              ]
            }
          ]
        }
        """)
        XCTAssertEqual(filters.rows.first?.type, "theme")
        XCTAssertEqual(filters.rows.first?.items.first?.id, "cate_7")
        XCTAssertEqual(filters.rows.first?.items.last?.id, "123")

        let seasons = try decode(HGSeasonsResponse.self, """
        {
          "series_id": "123",
          "series_title": "测试短剧第二季",
          "base_title": "测试短剧",
          "season": 2,
          "copyright": "制作方",
          "seasons": [
            { "series_id": "122", "title": "测试短剧", "cover": "", "episode_cnt": 80, "copyright": "制作方", "season": 1, "score": 95 }
          ]
        }
        """)
        XCTAssertEqual(seasons.season, 2)
        XCTAssertEqual(seasons.seasons.first?.seriesID, "122")
        XCTAssertEqual(seasons.seasons.first?.score ?? 0, 95, accuracy: 0.001)
    }

    func testDecodePlayAndVideoInfo() throws {
        let play = try decode(HGPlayResponse.self, """
        {
          "series_id": "123",
          "title": "测试短剧",
          "note": "note",
          "episodes": [
            {
              "index": 1,
              "vid": "v1",
              "title": "第一集",
              "duration": 100,
              "encrypted_url": "https://cdn.example.com/a.mp4",
              "backup": ["https://cdn.example.com/b.mp4"],
              "size": 12345678,
              "definition": "1080p",
              "url_is_http": true,
              "codec": "h264",
              "playable": true,
              "stream_url": "/stream?vid=v1"
            }
          ]
        }
        """)
        XCTAssertEqual(play.episodes.first?.streamURL?.absoluteString, "https://hg.kkgy.cc:2025/stream?vid=v1")
        XCTAssertEqual(play.episodes.first?.backup.count, 1)
        XCTAssertEqual(play.episodes.first?.size, 12345678)

        let info = try decode(HGVideoURLInfo.self, """
        { "vid": "v1", "url": "https://cdn/a.mp4", "size": "2048", "definition": "720p", "codec": "hevc", "playable": true }
        """)
        XCTAssertEqual(info.size, 2048)
        XCTAssertEqual(info.directURL?.absoluteString, "https://cdn/a.mp4")
    }

    func testDecodeShareResult() throws {
        let share = try decode(HGShareResult.self, """
        {
          "ok": true,
          "share_url": "https://novelquickapp.com/s/abc",
          "landing_url": "https://novelquickapp.com/player/123",
          "redirects": 2,
          "page_type": "video",
          "content_type": "short_play",
          "series_id": "123",
          "title": "测试短剧",
          "cover": "https://p3.fqnovelpic.com/a.jpg",
          "intro": "简介",
          "episode_cnt": 80,
          "episode": { "index": 5, "vid": "v5", "total": 80 },
          "meta": null,
          "candidates": [],
          "copyright": "制作方",
          "matched_by": "title_exact",
          "verified": true,
          "episodes_url": "/episodes?series_id=123"
        }
        """)
        XCTAssertEqual(share.seriesID, "123")
        XCTAssertEqual(share.episode?.index, 5)
        XCTAssertTrue(share.verified)
        XCTAssertNil(share.meta)
        XCTAssertEqual(share.redirects, 2)
    }

    // MARK: - Emby

    func testDecodeEmbyStatusWithTaskAndSeries() throws {
        let status = try decode(HGEmbyStatus.self, """
        {
          "ok": true,
          "library_dir": "/app/library",
          "quality": "1080p",
          "stream_base_url": "https://hg.kkgy.cc:2025",
          "emby_notify_enabled": false,
          "sync_interval_min": 360,
          "tracked": [
            {
              "series_id": "123",
              "title": "测试短剧",
              "folder": "测试短剧 [123]",
              "status": "连载中",
              "episode_count": 80,
              "last_sync_at": "2026-01-01T00:00:00.000Z",
              "last_error": "",
              "added_at": "2026-01-01T00:00:00.000Z",
              "added_by": "admin",
              "categories": ["都市"],
              "abstract": "",
              "cover": "",
              "group_id": "g1",
              "base_title": "测试短剧",
              "season": 1,
              "copyright": "制作方"
            }
          ],
          "tasks": [
            {
              "id": "abcdef123456",
              "type": "add_show",
              "series_id": "123",
              "series_ids": ["123"],
              "title": "测试短剧",
              "status": "running",
              "message": "正在加入",
              "error": "",
              "progress": {
                "phase": "adding",
                "seasons_total": 2,
                "seasons_done": 1,
                "episodes_total": 160,
                "episodes_done": 80,
                "written": 80,
                "current_season": 2,
                "current_episodes_total": 80,
                "current_episodes_done": 10
              },
              "force": false,
              "delete_files": false,
              "periodic": false,
              "series_titles": { "123": "测试短剧" },
              "created_by": "admin",
              "created_at": "2026-01-01T00:00:00.000Z",
              "updated_at": "2026-01-01T00:00:01.000Z",
              "started_at": "2026-01-01T00:00:00.500Z",
              "finished_at": ""
            }
          ],
          "recent_play_errors": [
            { "at": "2026-01-01T00:00:00.000Z", "vid": "v1", "status": 415, "detail": "VVC", "code": "BVC2_ONLY" }
          ],
          "last_sync_at": "2026-01-01T00:00:00.000Z",
          "last_emby_notify": null,
          "current_task_id": "abcdef123456",
          "queue_ids": [],
          "queued_count": 0,
          "series": {
            "series_id": "123",
            "tracked": true,
            "entry": { "series_id": "123", "title": "测试短剧", "season": 1 },
            "active_task": null,
            "last_task": null
          }
        }
        """)
        XCTAssertEqual(status.tracked.count, 1)
        XCTAssertEqual(status.tracked.first?.episodeCount, 80)
        XCTAssertEqual(status.tasks.first?.progress.phase, "adding")
        XCTAssertEqual(status.tasks.first?.progress.seasonsDone, 1)
        XCTAssertEqual(status.activeTask?.id, "abcdef123456")
        XCTAssertEqual(status.recentPlayErrors.first?.code, "BVC2_ONLY")
        XCTAssertNil(status.lastEmbyNotify)
        XCTAssertEqual(status.series?.tracked, true)
        XCTAssertEqual(status.series?.entry?.title, "测试短剧")
    }

    func testDecodeEmbyAddAndSyncAndDownload() throws {
        let add = try decode(HGEmbyAddResponse.self, """
        {
          "ok": true,
          "skipped_ids": ["456"],
          "task": {
            "id": "t1",
            "type": "add_show",
            "series_id": "123",
            "series_ids": ["123"],
            "title": "测试短剧",
            "status": "queued",
            "message": "排队中",
            "error": "",
            "progress": { "total": 0, "done": 0, "written": 0 },
            "created_at": "2026-01-01T00:00:00.000Z",
            "updated_at": "2026-01-01T00:00:00.000Z"
          }
        }
        """)
        XCTAssertEqual(add.skippedIDs, ["456"])
        XCTAssertEqual(add.task?.status, "queued")
        XCTAssertTrue(add.task?.isActive ?? false)
        XCTAssertEqual(add.task?.progress.total, 0)

        let sync = try decode(HGEmbySyncResponse.self, """
        {
          "ok": true,
          "results": [
            { "series_id": "123", "ok": true, "queued": true },
            { "series_id": "124", "ok": false, "error": "该剧还未加入 Emby 媒体库" }
          ]
        }
        """)
        XCTAssertEqual(sync.results?.count, 2)
        XCTAssertEqual(sync.results?.last?.error, "该剧还未加入 Emby 媒体库")

        let download = try decode(HGDownloadTask.self, """
        {
          "id": "dl_abc_1",
          "series_id": "123",
          "title": "测试短剧",
          "dir": "/app/download/测试短剧",
          "total": 10,
          "done": 8,
          "failed": [ { "index": 9, "error": "超时", "retries": 1 } ],
          "max_retries": 3,
          "status": "running",
          "error": null,
          "reused": false,
          "started_at": 1767225600000,
          "finished_at": 0
        }
        """)
        XCTAssertEqual(download.id, "dl_abc_1")
        XCTAssertEqual(download.done, 8)
        XCTAssertEqual(download.failed.first?.index, 9)
        XCTAssertEqual(download.maxRetries, 3)
        XCTAssertTrue(download.isRunning)
        XCTAssertEqual(download.progress, 0.8, accuracy: 0.001)
    }

    // MARK: - URL / APIClient helpers

    func testURLResolutionAndImageProxy() {
        XCTAssertEqual(
            HGURL.resolve("/stream?vid=1")?.absoluteString,
            "https://hg.kkgy.cc:2025/stream?vid=1"
        )
        XCTAssertEqual(
            HGURL.resolve("https://cdn.example.com/a.mp4")?.absoluteString,
            "https://cdn.example.com/a.mp4"
        )
        XCTAssertNil(HGURL.resolve(""))
        XCTAssertNil(HGURL.resolve("   "))

        let proxied = HGURL.imageProxyURL(for: "https://p3-sign.fqnovelpic.com/a.heic")
        XCTAssertEqual(proxied?.host, "hg.kkgy.cc")
        XCTAssertEqual(proxied?.path, "/img")
        XCTAssertTrue(proxied?.query?.contains("fqnovelpic.com") ?? false)

        let direct = HGURL.imageProxyURL(for: "https://example.com/a.jpg")
        XCTAssertEqual(direct?.absoluteString, "https://example.com/a.jpg")
    }

    func testAPIClientURLConstruction() {
        let client = APIClient(baseURL: URL(string: "https://hg.kkgy.cc:2025")!)
        XCTAssertEqual(
            client.streamURL(vid: "abc", quality: "1080p")?.absoluteString,
            "https://hg.kkgy.cc:2025/stream?vid=abc&quality=1080p"
        )
        XCTAssertEqual(
            client.streamURL(seriesID: "123", episode: 5)?.absoluteString,
            "https://hg.kkgy.cc:2025/stream?series_id=123&ep=5"
        )
        XCTAssertEqual(
            client.buildURL(path: "/rank", query: [
                URLQueryItem(name: "board", value: "hot"),
                URLQueryItem(name: "limit", value: "30"),
            ])?.absoluteString,
            "https://hg.kkgy.cc:2025/rank?board=hot&limit=30"
        )
        XCTAssertEqual(client.imageProxyURL(for: "https://p3.byteimg.com/a.jpg")?.path, "/img")
    }

    func testJSONValueRoundTrip() throws {
        let json = Data("{\"a\":1,\"b\":[true,\"x\",null]}".utf8)
        let value = try HGJSON.makeDecoder().decode(HGJSONValue.self, from: json)
        guard case .object(let dict) = value else {
            XCTFail("应为 object")
            return
        }
        XCTAssertEqual(dict["a"], HGJSONValue.number(1))
        XCTAssertEqual(dict["b"], HGJSONValue.array([.bool(true), .string("x"), .null]))
    }

    func testKeychainSavedSessionCodable() throws {
        let saved = HGSavedSession(token: "tok", expiresAt: 1767225600, domain: "hg.kkgy.cc",
                                   path: "/", secure: true, savedAt: 1767225600)
        let data = try JSONEncoder().encode(saved)
        let decoded = try JSONDecoder().decode(HGSavedSession.self, from: data)
        XCTAssertEqual(decoded, saved)
    }

    func testAPIErrorDescriptions() {
        XCTAssertEqual(APIError.unauthorized.errorDescription, "未登录或会话已过期，请重新登录")
        XCTAssertEqual(APIError.server("错误详情").errorDescription, "错误详情")
        XCTAssertEqual(APIError.decoding.errorDescription, "数据解析失败")
        XCTAssertEqual(APIError.network.errorDescription, "网络连接失败，请稍后重试")
        XCTAssertEqual(APIError.invalidURL.errorDescription, "无效的请求地址")
    }
}

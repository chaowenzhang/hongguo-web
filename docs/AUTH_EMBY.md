# 账号体系 + Emby 联动

这是本 fork 在原版 [sunnysky123/hongguo-web](https://github.com/sunnysky123/hongguo-web) 上新增的能力，保持零第三方依赖（Node 内置模块 + JSON 文件存储）。

## 角色

| 角色 | 权限 |
|---|---|
| `admin` 管理员 | 全部原功能（搜索/观看/下载）+ 播放页「加入 Emby」+ Emby 入库管理（列表、同步、队列、移除、播放失败记录）+ 账号管理 |
| `user` 普通用户 | 搜索/观看/下载等原功能；**看不到「加入 Emby」按钮**，调用 `/api/emby/*`、`/api/admin/users*` 返回 403 |
| 未登录 | 页面 302 到 `/login`，接口 401；仅 `/login`、`/setup`、`/health`、`/v/<token>/<vid>.mp4` 免登录 |

## 首次启动（强制改密）

- 首次启动（`server/config/users.json` 不存在）会创建默认管理员 **`admin / admin`**，并标记 `must_reset`。
- 用 `admin / admin` 在 `/login` 登录后会被强制跳到 `/setup`，必须设置**新的用户名**和**新的密码**（不能沿用原用户名/原密码，密码至少 6 位）后才能进入系统。
- 忘记密码：删除 `server/config/users.json` 后重启容器，恢复默认 `admin / admin` 并重新走强制改密。
- 管理员在 `/admin/users`（顶栏 👥）创建、禁用、删除账号，修改角色/重置密码、搜索账号。

## 账号 / 会话存储

- `server/config/users.json`：账号（scrypt 加盐哈希，不存明文密码）。
- `server/config/sessions.json`：会话（只存 token 的 sha256；默认 7 天过期，可用 `SESSION_TTL_DAYS` 调整）。
- 登录态：`HttpOnly` Cookie `hg_session`（`SameSite=Lax`；经 HTTPS 反代时自动加 `Secure`，可用 `COOKIE_SECURE=1|0` 强制）；脚本客户端也可用 `Authorization: Bearer <token>`（登录接口返回的 `token`）。

## 管理员 API

| 方法 | 路径 | 说明 |
|---|---|---|
| POST | `/api/auth/login` | `{username,password}` → 设置 Cookie，并返回 `{token,user,must_reset_credentials}`（限流） |
| GET | `/api/auth/me` | 当前用户 |
| POST | `/api/auth/logout` | 退出并吊销当前会话 |
| POST | `/api/auth/credentials` | 首次强制改密（或登录用户自改）：`{username,password}`（新用户名/新密码） |
| GET | `/api/admin/users?q=` | 账号列表/搜索（管理员） |
| POST | `/api/admin/users` | 创建账号 `{username,password,role:'user'|'admin'}`（管理员） |
| PATCH | `/api/admin/users/:id` | 修改角色/启用状态/用户名/重置密码（管理员；保护最后一个管理员、不能禁用/删除自己） |
| DELETE | `/api/admin/users/:id` | 删除账号（管理员） |
| GET | `/api/emby/seasons?series_id=` | 列出该剧所属的同剧所有季（季号/集数/是否已入库），按基础名 + 制作方(copyright) 归组（管理员；后台「整剧入库」任务也用它展开季） |
| GET | `/api/emby/status?series_id=` | Emby 配置摘要、已入库列表、同步任务队列、播放失败记录；带 `series_id` 时附带该剧的入库/任务状态（包含进行中的 `add_show` 整剧入库任务）（管理员） |
| POST | `/api/emby/add` | `{series_id}` 或批量 `{series_ids:[...]}`（兼容旧 `season_ids` 别名）：**只入队异步 `add_show` 整剧入库任务并立即返回**，后台自动解析同剧所有季、加入全部未入库的季（同剧多季写入同一剧目录的 `Season 0N/`）；root series_id 已入库的自动跳过并在 `skipped_ids` 返回（管理员） |
| POST | `/api/emby/sync` | `{series_id}` 同步单季；`{series_ids:[...]}` 批量同步整部剧各季；不带 series_id/series_ids 时 `{force:true|false}` 全部同步/只检查未完结（管理员） |
| POST | `/api/emby/tasks/:id/retry` | 重试失败任务（管理员） |
| DELETE | `/api/emby/series/:id?delete=1` | 移除已入库的剧，`delete=1` 同时删除库文件（管理员） |

## Emby 联动

- 管理员在任意短剧播放页点「下载」旁边的 **「加入 Emby」**（无剧集上下文的单集播放不显示）。
  - **一键异步整剧入库（1.7.0）**：点击后不再先「读取季」或弹二次勾选；请求只做入队并立刻返回（毫秒级），后台单并发队列自动解析该剧同剧所有季，把**所有未入库的季**加入 Emby（跳过已入库的季），同剧多季写入同一剧目录的 `Season 01/02/…`。按钮在队列完成前显示「入库中…」，完成后变灰显示「已加入 Emby」。
  - **已加入的季**：按钮禁用不可点；重新同步请到 `/emby` 管理页。若同剧还有未入库的季（例如之前只加了某季），在未入库那一季的播放页点「加入 Emby」会自动补齐进同一个剧目录。
  - **列表批量入库（1.7.0）**：管理员在首页推荐 / 榜单 / 最新 / 筛选 / 搜索结果等卡片列表，点顶栏 **☑** 进入批量选择模式；已入库的卡片显示「已入库」并置灰不可选，其余卡片点击勾选（底部操作条支持 全选未入库 / 清空 / 退出批量 / 加入 Emby(N 部)）。提交后后台对每部剧执行整剧入库（自动展开全部季、跳过已入库），一个批次一个异步任务；卡片正常模式下也会为管理员显示「已入库」角标。
- **多季合并**：同一部剧（基础名归一化 + 制作方 copyright 相同）的所有季写入同一个 Emby 剧目录，按 `Season 01/`、`Season 02/`… 分季；Emby 里显示为一部剧的多个季，而不是多部独立剧。之后再加入其它季会自动并进同剧目录。
- **制作方校验（1.6.1 修正）**：分集详情通常不返回制作方，会从搜索结果按 `series_id` 反查 `copyright`（完整剧名搜不到时依次用去季号基础名、标点切出的前半段、去标点名、短前缀兜底）。**制作方不同的同名剧绝不合并**（例如《两万年修仙满级回现代，我让全家横着走》750 集/树下的椰子 与《…第二季》708 集/瑭天影视 是两部不同剧）；**反查不到制作方时宁可不合并**：该剧独占一个组、季选择列表中不展示其它季。同组同季号异常重复时自动拆成独立目录避免互相覆盖。
- 旧状态升级：`emby.json` 的 `schema_version` 低于 3（包括 1.5.0 的每季独立目录与 1.6.0 初版错误分组）时，启动约 5 秒后自动以 `created_by=migrate` 入队一次「全部强制同步」，按新的制作方校验重新分组、重建目录并清理旧目录，然后触发 Emby 刷新；只迁移一次（`schema_version` 置 3）。
- 服务端后台以单并发队列顺序执行任务（排队/进行中/完成/失败、分季进度、失败重试），在 **`/emby`**（顶栏 📺）查看管理。
- **`/emby` 入库管理页（1.8.0 优化）**：
  - 顶部统计卡（已入库剧数/季数、总集数、队列、播放失败）；搜索框（按剧名/季名/series_id/制作方过滤）+ 状态筛选（全部/连载中/已完结/有错误）+ 排序（最近添加/最近同步/剧名/季数最多）；入库配置折叠展示。
  - **同步队列面板（置顶）**：明确区分「处理中（当前任务）/ 排队中（按真实队列顺序 #1、#2…）/ 历史任务」；当前任务显示大进度条、季进度、当前第 N 季集数进度、总集数进度、已写入文件数、处理速度（集/分与文件/分，每秒刷新）、已用时间、预计剩余时间；解析季信息阶段显示不确定进度动画。排队项显示位置、剧名、发起人、提交时间、前面还有几项。历史任务默认折叠，可按 全部/失败/完成 过滤、显示耗时并重试失败任务。
  - **已入库短剧改为紧凑卡片网格**（封面 + N 季 + 完结/连载 + 总集数 + 有错误角标 + 剧名/制作方），大幅节省空间；**点击卡片弹出详情弹窗**，弹窗内展示封面/制作方/题材/目录路径/总季数总集数、支持「同步整部剧」，并以季卡片列出每季（S01 徽标、标题、集数/状态/最近同步/添加人、错误提示、同步本季/移除本季）；轮询时弹窗内容自动更新，Esc/点击遮罩/关闭按钮收起。
- 后台任务数据结构（1.8.0）：`/api/emby/status` 新增 `queue_ids`（排队顺序，不含当前处理任务）、任务新增 `series_titles`（提交时前端传入的剧名映射）、`updated_at`；`add_show` 任务的 `progress` 含 `phase`（resolving/adding/done）、`seasons_total/seasons_done`、`episodes_total/episodes_done`、`current_season/current_episodes_done/current_episodes_total`、`written`；`/api/emby/add` 可带 `title` 或 `titles:{series_id:剧名}` 用于队列展示。
- 入库会生成 Emby「电视剧」库可识别的本地文件：
  - `library/<基础名> [grp-<hash>]/tvshow.nfo`、`poster.jpg`（同剧共用一个剧目录）
  - `library/<基础名> [grp-<hash>]/Season 0N/<基础名> - S0NE001.strm` + 同名 `.nfo`（每集，S01E001 / S02E001…）
- 旧版（1.5.0 及之前，每季独立目录）的已入库状态：启动后检测到缺少新结构字段会自动延迟几秒入队一次「全部强制同步（发起人 migrate）」，把旧目录按多季分组重建后清理旧目录，并触发 Emby 刷新；只迁移一次。也可以随时在 `/emby` 点「全部强制同步」手动整理。
- `.strm` 内容为 `<EMBY_STREAM_BASE_URL>/v/<token>/<vid>.mp4`。该路由**免 Cookie**、令牌在路径中、支持 GET/HEAD 与 Range 206；HEAD 只调用 `/video_url` 不触发整集解密。
- 定时同步：默认每 360 分钟检查一次「已入库且未完结」的剧；已完结的自动跳过；可用 `EMBY_SYNC_INTERVAL_MIN=0` 关闭，只保留手动同步。
- 配置了 `EMBY_URL` + `EMBY_API_KEY` 时，入库/同步/移除有文件变化会调用 `POST /Library/Refresh`（`X-Emby-Token`）通知 Emby 扫描。
- **VVC/ByteVC2 集**：`/v` 复用 `Stream.ensureDecrypted`，只有 VVC 片源的集返回 415（`code=BVC2_ONLY`）并记入「最近播放失败」，Emby 中该集表现为无法播放。需要本机支持 VVC 的播放器或后续增加转码兜底。

## 环境变量

| 变量 | 默认 | 说明 |
|---|---|---|
| `EMBY_LIBRARY_DIR` | `/app/library`（镜像内） | Emby 媒体库目录（容器内路径），挂载给 Emby 读取 |
| `EMBY_STREAM_BASE_URL` | 空 | 写入 `.strm` 的地址前缀，**必须填 Emby Server 能访问到的本服务地址**（如 `http://<宿主IP>:8000` 或现有反代 `https://hongguo.kkgy.cc:2025`）；未设置时首次操作按管理页请求的 `Host`/`X-Forwarded-*` 推导并保存 |
| `EMBY_QUALITY` | `1080p` | `/v` 播放输出清晰度（传给 `/stream` 的 quality） |
| `EMBY_SYNC_INTERVAL_MIN` | `360` | 定时同步间隔（分钟），`0` 关闭 |
| `EMBY_URL` / `EMBY_API_KEY` | 空 | 可选，Emby 地址与 API Key，用于自动通知刷新媒体库 |
| `SESSION_TTL_DAYS` | `7` | 登录会话有效天数 |
| `COOKIE_SECURE` | `auto` | Cookie Secure 标记：`auto`（按 X-Forwarded-Proto/HTTPS 自动）/ `1` 强制 / `0` 关闭 |

原版环境变量（`BIND_HOST`、`PORT`、`HG_OPEN_BROWSER`、`HONGGUO_DATA_DIR`、`HONGGUO_DOWNLOAD_DIR`、`HONGGUO_CACHE_MAX_FILES`、`ADMIN_TOKEN` 等）继续有效。

限流说明：旧数据接口按登录账号限流，默认 `RATE_PER_MIN=120` 次/分钟（仅元数据/操作类接口：搜索、榜单、分集、播放地址等）。1.7.1 起封面代理 `/img`、播放 `/stream`、预热 `/prewarm`、诊断上报 `/client-event`、`/metrics/batch`、下载/转码状态轮询不再计入该限额，避免正常刷列表、播放时误报「超过限流 120/分钟」。如确实需要更高上限，在 compose 中设置 `RATE_PER_MIN`（例如 `300` 或 `600`）并重建容器；被限流时响应带 `Retry-After: 60`。

## Emby 侧设置

1. 在 compose 中把宿主机目录挂到 `/app/library`（例如 `/vol1/1000/固态/docker/hongguo/library:/app/library`），并确保 Emby 的容器/媒体库能读到同一个宿主机目录。
2. Emby 新建「电视剧」媒体库指向该目录；开启 **NFO 元数据读取**，关闭网络刮削（NFO 中带 `lockdata=true`，并按红果标题/简介写入）。
3. 同步后 Emby 若未配置自动刷新，在 Emby 里手动点一次「扫描媒体库」。

## 安全提示

- 首次部署后请立刻用 `admin/admin` 登录并改密；公网暴露前先完成改密。
- 账号管理、Emby 管理接口都在服务端强制校验 `admin` 角色；前端隐藏按钮只是体验优化。
- 旧的免登录 `/api-key` 行为已取消；登录后 `/api-key` 仍可返回本机链路密钥，仅用于兼容旧前端/工具，不再作为登录凭证。
- 原 `/stats`、`/admin/keys` 仍需 `ADMIN_TOKEN`（`x-admin-token` 或 `admin_token`）。

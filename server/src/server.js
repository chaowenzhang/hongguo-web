'use strict';
/**
 * 红果短剧 Web 服务。
 *
 * 基于 Node 内置 http 模块实现，零第三方依赖。
 *
 * 路由：/ /health /api-key /search /rank /latest /filters
 *       /browse /episodes /play /stream /video_url /img
 *       /share/resolve /download/task /prewarm /stats /metrics/batch /admin/keys
 */

const http = require('http');
const fs = require('fs');
const path = require('path');

const KeyStore = require('./core/keystore');
const Auth = require('./core/auth');
const Users = require('./core/users');
const { EmbyService, EmbyError } = require('./service/emby');
const Safeguards = require('./core/safeguards');
const Client = require('./service/client');
const ShareLink = require('./service/share-link');
const Download = require('./service/download');
const Transcode = require('./service/transcode');
const Res = require('./service/res');
const Stream = require('./service/stream');
const AppSource = require('./service/app-source');
const Guard = require('./service/upstream-guard');
const Http = require('./util/http');
const Json = require('./util/json');
const Config = require('./util/config');
const Log = require('./util/log');
const { LruCache, errMsg } = require('./util/common');

/** 免鉴权路径。 */
// 最近 /stream 请求的环形缓冲：平板上的 node stdout 读不到，只能靠 /health 取证。
const RECENT_STREAMS = [];

/** 客户端事件（开播/切集/重试/失败层）环形缓冲：远程看「用户实际经历」的因果链。 */
const CLIENT_EVENTS = [];
const CLIENT_EVENTS_MAX = 40;
const RECENT_MAX = 20;

/**
 * 不计入「RATE_PER_MIN/分钟」账号限流的高频/媒体类路径：
 *  - /img      列表每张封面都会请求一次（30 张卡 = 30 次），不能算额度
 *  - /stream   视频起播、拖动进度、切集 Range 请求
 *  - /prewarm  自动连播/前端后台预热
 *  - /client-event、/metrics/batch 播放诊断/进度上报（失败静默的后台请求）
 *  - /download/task   下载进度轮询（GET 状态查询频率高；任务本身另有并发限制）
 *  - /transcode/status 转码状态轮询
 */
const RATE_LIMIT_EXEMPT = new Set([
  '/img', '/stream', '/prewarm', '/client-event', '/metrics/batch',
  '/download/task', '/transcode/status',
]);

/** 旧的数据/动作接口路径：未登录时这些要返回 401 JSON，而不是 302 到登录页。 */
const DATA_PATHS = new Set([
  '/api-key', '/search', '/search/page', '/rank', '/latest', '/filters', '/browse',
  '/episodes', '/seasons', '/play', '/stream', '/video_url', '/img', '/share/resolve',
  '/download', '/download/task', '/download/task/retry', '/prewarm', '/transcode/status',
  '/client-event', '/metrics/batch', '/stats',
]);

function isDataRequest(method, pathname) {
  if (pathname.startsWith('/api/')) return true;
  if (pathname.startsWith('/admin/keys')) return true;
  if (method !== 'GET' && method !== 'HEAD') return true;
  return DATA_PATHS.has(pathname);
}

function publicUser(u) {
  return {
    id: u.id,
    username: u.username,
    role: u.role,
    enabled: u.enabled,
    must_reset: u.must_reset === true,
    created_at: u.created_at || '',
    updated_at: u.updated_at || '',
    last_login_at: u.last_login_at || '',
  };
}

/** 由请求推导浏览器/反代看到的站点根地址（用于 .strm 里 Emby 可访问的前缀）。 */
function reqOrigin(req) {
  const h = req && req.headers ? req.headers : {};
  const xfProto = String(h['x-forwarded-proto'] || '').split(',')[0].trim().toLowerCase();
  const proto = xfProto === 'https' ? 'https' : (xfProto === 'http' ? 'http' : (req.socket && req.socket.encrypted ? 'https' : 'http'));
  let host = String(h['x-forwarded-host'] || h.host || '').split(',')[0].trim();
  if (!host) host = '127.0.0.1';
  return proto + '://' + host;
}

/** 触发空闲清理的桶数量阈值：HG_RATE_BUCKETS_MAX，默认 4096。 */
const RATE_BUCKETS_MAX = Config.num('runtime.rate_buckets_max', 4096);

/** 桶空闲多久后回收：HG_RATE_BUCKET_IDLE_MS，默认 10 分钟。 */
const RATE_BUCKET_IDLE_MS = Config.num('runtime.rate_bucket_idle_ms', 600) * 1000;

/** 图片代理允许的域名。 */
const IMG_HOSTS = ['fqnovelpic.com', 'byteimg.com', 'qznovelvod.com', 'douyinpic.com', 'pstatp.com'];

/**
 * 图片字节缓存（访问序 LRU + 字节上限）。
 *
 * 历史问题：只按「条数 < 1000」判断能否写入，却从不淘汰，且完全不考虑单张
 * 图片的字节大小（HEIC 封面可达数百 KB）。现在改为 LRU + 字节上限。
 */
/** 图片缓存字节上限：HG_IMG_CACHE_MAX_MB，默认 64MB。 */
const IMG_CACHE_MAX_BYTES = Config.num('runtime.cache.img_max_mb', 64) * 1024 * 1024;

/** 单张图片上限：HG_IMG_MAX_KB，默认 4MB，超限不缓存。 */
const IMG_MAX_BYTES = Config.num('runtime.cache.img_max_kb', 4096) * 1024;

/** 图片缓存：无 TTL，仅受字节上限约束（实现见 util/common.LruCache）。 */
const imgCache = new LruCache({
  maxBytes: IMG_CACHE_MAX_BYTES,
  maxItemBytes: IMG_MAX_BYTES,
  weigh: (b) => b.length,
});

function imgCacheGet(url) {
  return imgCache.get(url);
}

function imgCachePut(url, data) {
  imgCache.setForever(url, data);
}

class Server {
  constructor() {
    this.keys = KeyStore.store();

    // 管理口令优先级：环境变量 > apikeys.json 的 admin_token > 首次生成并写回文件。
    // 不设环境变量时以文件为准，重启后沿用同一个值（早期版本每次启动
    // 随机生成，重启即失效，脚本化的管理调用无法稳定使用）。
    const tok = Log.env('ADMIN_TOKEN', null);
    let fresh = false;
    if (tok !== null && tok !== undefined && tok !== '') {
      this._adminToken = tok;
    } else {
      this._adminToken = this.keys.ensureAdminToken();
      fresh = this.keys.adminTokenFresh();
    }
    this._adminTokenFresh = fresh;
    this.ratePerMin = Log.envInt('RATE_PER_MIN', 120);

    const wd = Log.env('WEB_DIR', null);
    this.webDir = (wd !== null && wd !== undefined) ? wd : path.join(process.cwd(), 'web');

    this.startTime = Date.now();
    this.buckets = new Map();
    this.stats = { requests: 0, errors: 0, risk: 0, authFail: 0 };
    this.httpServer = null;

    // 账号 / 会话 / Emby 联动
    this.users = new Users.UserStore();
    this.sessions = new Users.SessionStore();
    this.loginLimiter = new Auth.LoginLimiter();
    this.emby = new EmbyService();
    this.emby.startPeriodic();
    this.emby.scheduleMigrationIfNeeded();
  }

  /** 管理口令。 */
  adminToken() { return this._adminToken; }

  /** 本次启动的管理口令是否为新生成（控制台据此决定是否提示）。 */
  adminTokenFresh() { return this._adminTokenFresh; }

  /**
   * 首次启动自动签发一把本地链路密钥，避免用户手动配置。
   * 已有密钥时返回 null（不打扰）。
   */
  ensureBootstrap() {
    return this.keys.ensureBootstrap();
  }

  // ==================== 启动 ====================

  /**
   * 创建并启动 HTTP 服务。
   * 返回 Promise，resolve 出底层 http.Server（listen 成功后）。
   */
  start(host, port) {
    this.httpServer = http.createServer((req, res) => {
      this.handle(req, res).catch((e) => {
        Log.error('未捕获的处理异常: ' + (e && e.message ? e.message : e), e);
        try { Res.fail(req, res, 500, 'internal error'); } catch (e2) { /* headers sent */ }
      });
    });
    return new Promise((resolve, reject) => {
      this.httpServer.once('error', reject);
      this.httpServer.listen(port, host, () => {
        Log.info('红果短剧 Web API  http://' + host + ':' + port);
        Log.info('前端页面        http://' + host + ':' + port + '/ui');
        resolve(this.httpServer);
      });
    });
  }

  /**
   * 签名后端状态（/health 与 /stats 用）。
   *
   * 保持「数组 + ready 字段」的形状：签名恒由进程内的 medusa-v5 计算，
   * 因此只有一个恒就绪的条目。
   */
  /**
   * 播放链路诊断：熔断/探测位与播放身份轮换进度（/health 用）。
   *
   * 取流失败的典型症状是「App 接口返回空响应」，服务端会按身份熔断并轮换；
   * 这两个状态是判断「是否真的发生过自动换身份自愈」的唯一可远程读取的证据。
   */
  static playbackState() {
    const m = Json.obj();
    try {
      const st = Guard.state();
      m.circuit_open = st.open;
      m.circuit = st;
    } catch (e) {
      m.circuit_error = errMsg(e);
    }
    try {
      m.identity = AppSource.identityState();
      // 最近取流记录：判断「UI 是否真的自动切到了下一集」的唯一远程证据。
      m.recent_streams = RECENT_STREAMS.slice(-12).reverse();
    } catch (e) {
      m.identity_error = errMsg(e);
    }
    return m;
  }

  static signBackends() {
    const m = Json.obj();
    m.url = 'local';
    m.ready = true;
    m.probe = 'medusa-v5';
    return [m];
  }

  // ==================== 主处理 ====================

  async handle(req, res) {
    try {
      const rawUrl = req.url || '/';
      const qIdx = rawUrl.indexOf('?');
      const rawPath = qIdx >= 0 ? rawUrl.substring(0, qIdx) : rawUrl;
      const rawQuery = qIdx >= 0 ? rawUrl.substring(qIdx + 1) : null;
      let pathname;
      try {
        pathname = Http.urldecode(rawPath);
      } catch (e) {
        pathname = rawPath;
      }
      const method = req.method;
      const q = Http.parseQuery(rawQuery);

      // CORS 预检
      if (method === 'OPTIONS') {
        res.writeHead(204, {
          'Access-Control-Allow-Origin': '*',
          'Access-Control-Allow-Methods': 'GET,HEAD,POST,PATCH,DELETE,OPTIONS',
          'Access-Control-Allow-Headers': 'content-type,x-api-key,x-admin-token,range,authorization',
          'Access-Control-Max-Age': '86400',
        });
        res.end();
        return;
      }

      // ---- 免登录入口 ----
      if (method === 'GET' && pathname === '/health') {
        await this.route(req, res, method, pathname, q);
        return;
      }
      if (method === 'GET' && (pathname === '/login' || pathname === '/setup')) {
        await this.servePage(res, pathname === '/login' ? 'login.html' : 'setup.html');
        return;
      }
      if (method === 'GET' && pathname === '/favicon.ico') {
        await Res.serveStatic(req, res, pathname, this.webDir);
        return;
      }
      // 给 Emby 的免 Cookie 播放路由：令牌在路径里
      const vm = /^\/v\/([a-f0-9]+)\/(\d{1,30})\.mp4$/.exec(pathname);
      if (vm && (method === 'GET' || method === 'HEAD')) {
        await this.handleEmbyStream(req, res, vm[1], vm[2], method === 'HEAD');
        return;
      }
      if (method === 'POST' && pathname === '/api/auth/login') {
        await this.handleAuthApi(req, res, method, pathname, q, null);
        return;
      }

      // ---- 登录态解析 ----
      const auth = Auth.authenticate(req, this.users, this.sessions);
      if (pathname === '/api/auth' || pathname.startsWith('/api/auth/')) {
        await this.handleAuthApi(req, res, method, pathname, q, auth);
        return;
      }
      const dataReq = isDataRequest(method, pathname);
      if (!auth) {
        this.stats.authFail++;
        if (!dataReq && (method === 'GET' || method === 'HEAD')) {
          res.writeHead(302, { Location: '/login', 'Cache-Control': 'no-store' });
          res.end();
          return;
        }
        Res.fail(req, res, 401, '未登录或会话已过期，请先登录', 'code', 'UNAUTHENTICATED');
        return;
      }
      const user = auth.user;
      if (user.must_reset) {
        if (!dataReq && method === 'GET') {
          res.writeHead(302, { Location: '/setup', 'Cache-Control': 'no-store' });
          res.end();
          return;
        }
        Res.fail(req, res, 403, '首次使用必须重新设置账号和密码', 'code', 'MUST_CHANGE_CREDENTIALS');
        return;
      }

      // ---- 管理员独立页面 ----
      if (method === 'GET' && (pathname === '/admin/users' || pathname === '/emby')) {
        if (user.role !== 'admin') {
          res.writeHead(302, { Location: '/', 'Cache-Control': 'no-store' });
          res.end();
          return;
        }
        await this.servePage(res, pathname === '/emby' ? 'emby-admin.html' : 'admin-users.html');
        return;
      }

      // ---- 管理员 API / Emby 联动 API（仅 admin） ----
      if (pathname === '/api/admin/users' || pathname.startsWith('/api/admin/users/')) {
        await this.handleAdminUsersApi(req, res, method, pathname, q, auth);
        return;
      }
      if (pathname === '/api/emby' || pathname.startsWith('/api/emby/')) {
        await this.handleEmbyApi(req, res, method, pathname, q, auth);
        return;
      }

      // ---- 已登录用户才可访问的静态资源 ----
      if (method === 'GET' && Res.isStaticPath(pathname)) {
        await Res.serveStatic(req, res, pathname, this.webDir);
        return;
      }

      // 旧数据接口限流（按账号）：封面代理、播放流、客户端事件上报、下载任务轮询等
      // 高频/媒体类请求不计入 120/分钟 的元数据接口限额，否则正常刷列表、播放就会误报 429。
      if (!pathname.startsWith('/admin') && pathname !== '/stats'
          && !RATE_LIMIT_EXEMPT.has(pathname)) {
        if (!this.rateLimit('u:' + user.id)) {
          res.setHeader('Retry-After', '60');
          Res.fail(req, res, 429, '超过限流 ' + this.ratePerMin + '/分钟（可在 compose 环境变量设置 RATE_PER_MIN 提高上限）');
          return;
        }
      }
      this.stats.requests++;
      await this.route(req, res, method, pathname, q);

    } catch (e) {
      this.stats.errors++;
      if (e instanceof Safeguards.RiskControlError) this.stats.risk++;
      const isAuth = e instanceof Safeguards.AuthExpiredError;
      const m = Json.obj();
      m.detail = String(e && e.message !== null && e.message !== undefined ? e.message : e);
      if (e instanceof Safeguards.ApiError) {
        if (e.safeResponse !== null && e.safeResponse !== undefined) m.safe_response = e.safeResponse;
        if (e.diagnostic !== null && e.diagnostic !== undefined) m.response = e.diagnostic;
        if (e.modelShape !== null && e.modelShape !== undefined) m.model_shape = e.modelShape;
      }
      if (e && e.code) m.code = String(e.code);
      let status = 502;
      if (isAuth) status = 401;
      else if (e instanceof Users.AuthError || e instanceof EmbyError) status = Number(e.status) || 400;
      Res.json(req, res, status, m);
    }
  }

  /**
   * 限流。
   *
   * key 为 api_key；每个桶保存最近 60s 的时间戳。桶数超阈值时顺带淘汰空闲桶。
   */
  rateLimit(key) {
    const now = Date.now();
    if (this.buckets.size > RATE_BUCKETS_MAX) this.sweepBuckets(now);

    let arr = this.buckets.get(key);
    if (arr === undefined) {
      arr = [];
      this.buckets.set(key, arr);
    }
    // 原地压缩：保留最近 60s 内的记录
    let n = 0;
    for (let i = 0; i < arr.length; i++) {
      const t = arr[i];
      if (t > now - 60000) arr[n++] = t;
    }
    arr.length = n;
    if (n >= this.ratePerMin) {
      // 已超限
      return false;
    }
    arr.push(now);
    return true;
  }

  /** 淘汰空闲超时的桶。 */
  sweepBuckets(now) {
    for (const [k, arr] of this.buckets) {
      let newest = 0;
      for (const t of arr) if (t > newest) newest = t;
      if (now - newest > RATE_BUCKET_IDLE_MS) this.buckets.delete(k);
    }
  }

  checkAdmin(req, q) {
    let tok = header(req, 'x-admin-token');
    if (tok === null || tok === '') tok = q.admin_token !== undefined ? q.admin_token : '';
    return tok !== '' && tok === this._adminToken;
  }

  // ==================== 账号体系 / Emby 联动 ====================

  /** 返回 webDir 下的独立内联页面（登录、强制改密、账号管理、Emby 管理）。 */
  async servePage(res, filename) {
    try {
      const data = fs.readFileSync(path.join(this.webDir, filename));
      res.writeHead(200, {
        'Content-Type': 'text/html; charset=utf-8',
        'Cache-Control': 'no-store',
        'Content-Length': data.length,
      });
      res.end(data);
    } catch (e) {
      res.writeHead(404, { 'Content-Type': 'text/plain; charset=utf-8' });
      res.end('page not found');
    }
  }

  /** /api/auth/*：登录、当前用户、退出、首次强制改密。 */
  async handleAuthApi(req, res, method, pathname, q, auth) {
    if (pathname === '/api/auth/login' && method === 'POST') {
      const payload = await readJson(req);
      const username = String(payload.username === undefined || payload.username === null ? '' : payload.username).trim();
      const password = String(payload.password === undefined || payload.password === null ? '' : payload.password);
      if (username === '' || password === '') {
        Res.fail(req, res, 400, '请输入用户名和密码');
        return;
      }
      const limitKey = Auth.clientIp(req) + '|' + username.toLowerCase();
      const lim = this.loginLimiter.check(limitKey);
      if (lim.blocked) {
        res.setHeader('Retry-After', String(lim.retryAfterSec));
        Res.fail(req, res, 429, '登录失败次数过多，请 ' + lim.retryAfterSec + ' 秒后再试');
        return;
      }
      const u = this.users.authenticate(username, password);
      if (!u) {
        this.loginLimiter.fail(limitKey);
        this.stats.authFail++;
        Res.fail(req, res, 401, '用户名或密码错误');
        return;
      }
      this.loginLimiter.reset(limitKey);
      const s = this.sessions.create(u.id);
      res.setHeader('Set-Cookie', Auth.buildSessionCookie(s.token, Math.floor(s.ttl_ms / 1000), req));
      Res.json(req, res, 200, {
        ok: true,
        token: s.token,
        expires_at: s.expires_at,
        user: publicUser(u),
        must_reset_credentials: u.must_reset === true,
      });
      return;
    }

    if (!auth) {
      Res.fail(req, res, 401, '未登录或会话已过期', 'code', 'UNAUTHENTICATED');
      return;
    }
    const user = auth.user;

    if (pathname === '/api/auth/me' && method === 'GET') {
      Res.json(req, res, 200, {
        ok: true,
        user: publicUser(user),
        must_reset_credentials: user.must_reset === true,
      });
      return;
    }

    if (pathname === '/api/auth/logout' && method === 'POST') {
      this.sessions.revoke(auth.token);
      res.setHeader('Set-Cookie', Auth.clearSessionCookie(req));
      Res.json(req, res, 200, { ok: true });
      return;
    }

    if (pathname === '/api/auth/credentials' && method === 'POST') {
      const payload = await readJson(req);
      const nextName = payload.username !== undefined ? payload.username : payload.new_username;
      const nextPw = payload.password !== undefined ? payload.password : payload.new_password;
      const updated = this.users.changeCredentials(user.id, nextName, nextPw);
      // 其他设备上的旧会话全部失效，当前会话保留
      this.sessions.revokeUser(user.id, auth.session.token_hash);
      Log.info(`账号已重置默认凭据：${updated.username}（${updated.role}）`);
      Res.json(req, res, 200, {
        ok: true,
        user: publicUser(updated),
        must_reset_credentials: false,
      });
      return;
    }

    Res.fail(req, res, 404, '接口不存在');
  }

  /** /api/admin/users*：管理员账号管理。 */
  async handleAdminUsersApi(req, res, method, pathname, q, auth) {
    if (!auth || auth.user.role !== 'admin') {
      Res.fail(req, res, 403, '需要管理员权限');
      return;
    }
    const actor = auth.user;
    if (pathname === '/api/admin/users') {
      if (method === 'GET') {
        Res.json(req, res, 200, { ok: true, users: this.users.list(q.q !== undefined ? q.q : '') });
        return;
      }
      if (method === 'POST') {
        const p = await readJson(req);
        const u = this.users.create({
          username: p.username,
          password: p.password,
          role: p.role === undefined ? 'user' : p.role,
        });
        Log.info(`管理员 ${actor.username} 创建账号 ${u.username}（${u.role}）`);
        Res.json(req, res, 200, { ok: true, user: u });
        return;
      }
      Res.fail(req, res, 405, '请用 GET 或 POST');
      return;
    }
    const m = /^\/api\/admin\/users\/([a-f0-9]{6,24})$/.exec(pathname);
    if (!m) { Res.fail(req, res, 404, '接口不存在'); return; }
    const id = m[1];
    if (method === 'PATCH') {
      const p = await readJson(req);
      const patch = {};
      if (p.role !== undefined) patch.role = p.role;
      if (p.enabled !== undefined) patch.enabled = p.enabled !== false;
      if (p.username !== undefined) patch.username = p.username;
      if (p.password !== undefined && p.password !== null && p.password !== '') patch.password = p.password;
      const updated = this.users.update(id, patch, { actorId: actor.id });
      if (patch.password !== undefined) {
        this.sessions.revokeUser(id, id === actor.id ? auth.session.token_hash : null);
      }
      Log.info(`管理员 ${actor.username} 修改账号 ${updated.username}（role=${updated.role}, enabled=${updated.enabled}）`);
      Res.json(req, res, 200, { ok: true, user: updated });
      return;
    }
    if (method === 'DELETE') {
      const r = this.users.delete(id, { actorId: actor.id });
      this.sessions.revokeUser(id);
      Log.info(`管理员 ${actor.username} 删除账号 ${r.username}`);
      Res.json(req, res, 200, { ok: true, ...r });
      return;
    }
    Res.fail(req, res, 405, '请用 PATCH 或 DELETE');
  }

  /** /api/emby/*：管理员专属的 Emby 入库与队列管理。 */
  async handleEmbyApi(req, res, method, pathname, q, auth) {
    if (!auth || auth.user.role !== 'admin') {
      Res.fail(req, res, 403, '需要管理员权限');
      return;
    }
    const ctx = { baseUrl: reqOrigin(req), createdBy: auth.user.username };

    if (pathname === '/api/emby/seasons' && method === 'GET') {
      const sid = q.series_id !== undefined && q.series_id !== null ? String(q.series_id) : '';
      if (sid === '') { Res.fail(req, res, 400, '缺少 series_id'); return; }
      const r = await this.emby.seasonsFor(sid);
      Res.json(req, res, 200, Object.assign({ ok: true }, r));
      return;
    }
    if (pathname === '/api/emby/status' && method === 'GET') {
      const sid = q.series_id !== undefined && q.series_id !== null ? String(q.series_id) : '';
      const st = this.emby.status(sid);
      Res.json(req, res, 200, Object.assign({ ok: true }, st));
      return;
    }
    if (pathname === '/api/emby/add' && method === 'POST') {
      const p = await readJson(req);
      // 新逻辑：只入队「整剧入库」任务（默认加入同剧所有季），季解析/逐季写入都在后台异步执行。
      // 兼容旧调用：season_ids 视作 series_ids 的别名；实际都会展开为同剧所有未入库季。
      const rawList = Array.isArray(p.series_ids) ? p.series_ids
        : (Array.isArray(p.season_ids) && p.season_ids.length > 0 ? p.season_ids : [p.series_id]);
      const ids = [...new Set(rawList.map((x) => String(x === undefined || x === null ? '' : x).trim()).filter((x) => x !== ''))];
      if (ids.length === 0) { Res.fail(req, res, 400, '缺少 series_id / series_ids'); return; }
      const r = this.emby.enqueueAddShow(ids, {
        baseUrl: ctx.baseUrl,
        createdBy: ctx.createdBy,
        title: p.title || '',
        titles: p.titles && typeof p.titles === 'object' && !Array.isArray(p.titles) ? p.titles : undefined,
      });
      if (r && r.task) Log.info(`管理员 ${ctx.createdBy} 提交整剧入库任务 ${r.task.id}：${ids.length} 部（选 ${ids.join(',')}）`);
      Res.json(req, res, 200, Object.assign({ ok: true }, r));
      return;
    }
    if (pathname === '/api/emby/sync' && method === 'POST') {
      const p = await readJson(req);
      if (Array.isArray(p.series_ids) && p.series_ids.length > 0) {
        const ids = [...new Set(p.series_ids.map((x) => String(x === undefined || x === null ? '' : x).trim()).filter(Boolean))];
        const results = [];
        for (const id of ids) {
          try {
            const r = this.emby.enqueueSync(id, ctx);
            results.push(Object.assign({ series_id: id, ok: true }, r));
          } catch (e) {
            results.push({ series_id: id, ok: false, error: e && e.message ? e.message : String(e) });
          }
        }
        Res.json(req, res, 200, { ok: true, results });
        return;
      }
      if (p.series_id !== undefined && p.series_id !== null && String(p.series_id) !== '') {
        const r = this.emby.enqueueSync(p.series_id, ctx);
        Res.json(req, res, 200, Object.assign({ ok: true }, r));
        return;
      }
      const r = this.emby.enqueueSyncAll(p.force !== false, ctx);
      Res.json(req, res, 200, Object.assign({ ok: true }, r));
      return;
    }
    let m = /^\/api\/emby\/tasks\/([a-f0-9]{6,24})\/retry$/.exec(pathname);
    if (m && method === 'POST') {
      const r = this.emby.retryTask(m[1], ctx);
      Res.json(req, res, 200, Object.assign({ ok: true }, r));
      return;
    }
    m = /^\/api\/emby\/series\/(\d{1,30})$/.exec(pathname);
    if (m && method === 'DELETE') {
      const del = q.delete === '1' || q.delete === 'true';
      const r = this.emby.enqueueRemove(m[1], del, ctx);
      Res.json(req, res, 200, Object.assign({ ok: true }, r));
      return;
    }
    Res.fail(req, res, 404, '接口不存在');
  }

  /**
   * /v/<token>/<vid>.mp4：给 Emby 的免 Cookie 播放路由（令牌在路径中）。
   * GET 复用 /stream 的解密与 Range 逻辑；HEAD 只查直链信息，不触发整集解密。
   */
  async handleEmbyStream(req, res, token, vid, isHead) {
    if (!this.emby.validateStreamToken(token)) {
      res.writeHead(404, { 'Content-Type': 'text/plain; charset=utf-8' });
      res.end('not found');
      return;
    }
    if (isHead) {
      const info = await urlInfo(vid);
      if (!info || (info.url === undefined && info.codec !== 'bytevc2')) {
        Res.fail(req, res, 502, '无法获取该集信息');
        return;
      }
      // 不返回 Content-Length：有价值但非关键，真实长度由 GET 的 Content-Range 给出
      const headers = {
        'Content-Type': 'video/mp4',
        'Accept-Ranges': 'bytes',
        'Cache-Control': 'no-store',
        'X-Hongguo-Codec': String(info.codec || ''),
        'X-Hongguo-Playable': String(info.playable !== false),
        'X-Hongguo-Definition': String(info.definition || ''),
      };
      res.writeHead(200, headers);
      res.end();
      return;
    }
    let file;
    try {
      file = await Stream.ensureDecrypted(vid, this.emby.quality);
    } catch (e) {
      const code = e && e.code ? String(e.code) : '';
      const detail = e && e.message ? e.message : String(e);
      this.emby.logPlayError(vid, code === 'BVC2_ONLY' ? 415 : 502, detail, code);
      if (code === 'BVC2_ONLY') {
        Res.fail(req, res, 415, detail, 'code', 'BVC2_ONLY');
      } else {
        Res.fail(req, res, 502, detail, 'code', code || 'EMBY_STREAM_FAILED');
      }
      return;
    }
    await Res.streamFile(req, res, file, vid, vid + '.mp4');
  }

  // ==================== 路由分发 ====================

  async route(req, res, method, pathname, q) {
    // ---- 无需鉴权的基础接口 ----
    if (method === 'GET' && pathname === '/') {
      const m = Json.obj();
      m.service = '红果短剧 Web API';
      m.ui = '/ui';
      m.managed = Client.MANAGED;
      m.endpoints = [
        '/search?q=', '/rank?board=recommend|hot|new&limit=',
        '/latest?genre=short_play|comic_series|ai_series&only_today=true',
        '/filters?genre=short_play',
        '/browse?genre=ai_series&theme=玄幻&sort=hot_score&days=7',
        '/episodes?series_id=', '/seasons?series_id=[&title=&copyright=]',
        '/play?series_id=&ep=1-10',
        '/stream?series_id=&ep=1', '/stream?vid=&quality=1080p',
        '/prewarm?vid=', '/stats',
        '/share/resolve?text=（红果分享文案/链接，POST {text} 亦可）',
        '/download/task（POST {series_id,start,end} 批量下载剧集）',
      ];
      Res.json(req, res, 200, m);
      return;
    }

    if (method === 'GET' && pathname === '/health') {
      const m = Json.obj();
      m.ok = true;
      m.uptime_s = Math.floor((Date.now() - this.startTime) / 1000);
      m.sign_backends = Server.signBackends();
      m.playback = Server.playbackState();
      m.client_events = CLIENT_EVENTS.slice(-20).reverse();
      m.api_host = Client.HOST;
      Res.json(req, res, 200, m);
      return;
    }

    if (method === 'POST' && pathname === '/client-event') {
      const payload = await readJson(req);
      const name = Json.optStr(payload.name, '');
      if (name === '') {
        Res.fail(req, res, 400, 'name 不能为空');
        return;
      }
      const ev = Json.obj();
      ev.at = Date.now();
      ev.name = name.slice(0, 60);
      try {
        ev.data = JSON.stringify(payload.data === undefined ? null : payload.data).slice(0, 400);
      } catch (e) {
        ev.data = '';
      }
      CLIENT_EVENTS.push(ev);
      if (CLIENT_EVENTS.length > CLIENT_EVENTS_MAX) CLIENT_EVENTS.shift();
      const m = Json.obj();
      m.ok = true;
      Res.json(req, res, 200, m);
      return;
    }

    if (method === 'GET' && pathname === '/api-key') {
      let k = this.keys.firstEnabled();
      if (k === null) {
        const nk = this.keys.generate('auto');
        k = this.keys.get(nk);
      }
      const m = Json.obj();
      m.api_key = k.key;
      m.note = k.note;
      m.rate_per_min = this.ratePerMin;
      Res.json(req, res, 200, m);
      return;
    }

    // ---- 分享链接解析（粘贴整段文案也行，服务内部自己抠 URL） ----
    if (pathname === '/share/resolve' && (method === 'GET' || method === 'POST')) {
      let raw = '';
      if (method === 'POST') {
        const payload = await readJson(req);
        raw = firstText(payload.text, payload.url, payload.link);
      } else {
        raw = firstText(q.text, q.url, q.link, q.q);
      }
      if (raw === '') {
        Res.fail(req, res, 400, '缺少 text（红果分享文案或链接）');
        return;
      }
      let result;
      try {
        result = await ShareLink.resolve(raw);
      } catch (e) {
        if (e instanceof ShareLink.ShareLinkError) {
          Res.fail(req, res, e.status, e.message);
          return;
        }
        throw e;   // 上游异常交给 handle 统一转 502
      }
      Res.json(req, res, 200, result);
      return;
    }

    // ---- 数据接口 ----
    if (method === 'GET' && (pathname === '/search' || pathname === '/search/page')) {
      const query = q.q !== undefined ? q.q : '';
      if (query === '') {
        Res.fail(req, res, 400, '缺少 q');
        return;
      }
      const searchOff = intParam(q, 'offset', 0);
      const searchLimit = intParam(q, 'limit', 0);
      const m = Json.obj();
      m.query = query;
      // 首屏与续页走同一套逻辑，避免首屏拿不到 has_more 时前端只能乐观假设
      // 「还有更多」，结果总数不足一页时要多点一次才知道到底。
      const pg = await Client.searchPage(query, searchLimit, searchOff);
      m.count = pg.items.length;
      m.results = pg.items;
      m.has_more = pg.hasMore;
      m.next_offset = pg.nextSkip;
      Res.json(req, res, 200, m);
      return;
    }

    if (method === 'GET' && pathname === '/rank') {
      const board = q.board !== undefined ? q.board : 'recommend';
      const limit = intParam(q, 'limit', 30);
      if (!Object.prototype.hasOwnProperty.call(Client.RANK_BOARDS, board)) {
        Res.fail(req, res, 400, 'board 必须是 ' + Object.keys(Client.RANK_BOARDS).join('|'));
        return;
      }
      // offset>0 走分页路径（供无限滚动）；缺省保持原行为，首屏不受影响
      const offset = intParam(q, 'offset', 0);
      const m = Json.obj();
      m.board = board;
      m.name = Client.RANK_NAMES[board];
      // refresh=true（下拉刷新）：绕过榜单缓存并重置累积代次，从上游拉最新榜
      const refresh = q.refresh === 'true' || q.no_cache === 'true';
      if (offset > 0) {
        pagedBody(m, await Client.rankPage(board, limit, offset, refresh));
      } else {
        m.items = await Client.rank(board, limit, refresh);
      }
      Res.json(req, res, 200, m);
      return;
    }

    if (method === 'GET' && pathname === '/latest') {
      const genre = q.genre !== undefined ? q.genre : 'short_play';
      if (!Object.prototype.hasOwnProperty.call(Client.GENRES, genre)) {
        Res.fail(req, res, 400, 'genre 必须是 ' + Object.keys(Client.GENRES).join('|'));
        return;
      }
      const onlyToday = q.only_today !== 'false';
      const limit = intParam(q, 'limit', 120);
      const refresh = q.refresh === 'true' || q.no_cache === 'true';
      const mode = genre === 'short_play'
        ? (onlyToday ? '今日上新' : '最新上架')
        : '7天内上新·最新上架';
      const m = Json.obj();
      m.genre = genre;
      m.name = Client.GENRE_NAMES[genre];
      m.mode = mode;
      m.only_today = onlyToday;
      // offset>0 或带 seen 走分页路径；前端把已看过的 series_id 以逗号串回传，
      // 上游据此去重，因此续页内容不会与前面重复
      const offset = intParam(q, 'offset', 0);
      const seen = seenParam(q);
      if (offset > 0 || seen !== null) {
        pagedBody(m, await Client.latestPage(genre, onlyToday, limit, refresh, seen, offset));
      } else {
        const items = await Client.latest(genre, onlyToday, limit, refresh);
        m.count = items.length;
        m.items = items;
      }
      Res.json(req, res, 200, m);
      return;
    }

    if (method === 'GET' && pathname === '/filters') {
      const genre = q.genre !== undefined ? q.genre : 'short_play';
      if (!Object.prototype.hasOwnProperty.call(Client.GENRES, genre)) {
        Res.fail(req, res, 400, 'genre 必须是 ' + Object.keys(Client.GENRES).join('|'));
        return;
      }
      const rows = await Client.filters(genre);
      const m = Json.obj();
      m.genre = genre;
      m.name = Client.GENRE_NAMES[genre];
      m.rows = rows;
      Res.json(req, res, 200, m);
      return;
    }

    if (method === 'GET' && pathname === '/browse') {
      const genre = q.genre !== undefined ? q.genre : 'short_play';
      if (!Object.prototype.hasOwnProperty.call(Client.GENRES, genre)) {
        Res.fail(req, res, 400, 'genre 必须是 ' + Object.keys(Client.GENRES).join('|'));
        return;
      }
      const opts = {};
      for (const k of ['theme', 'setting', 'background', 'sort',
        'gender', 'days', 'status', 'limit']) {
        if (Object.prototype.hasOwnProperty.call(q, k)) opts[k] = q[k];
      }
      let items;
      let hasMore = false;
      let nextOffset = 0;
      const offset = intParam(q, 'offset', 0);
      const seen = seenParam(q);
      if (offset > 0 || seen !== null) {
        const pg = await Client.browsePage(genre, opts, seen, offset);
        items = pg.items;
        hasMore = pg.hasMore;
        nextOffset = pg.nextSkip;
      } else {
        items = await Client.browse(genre, opts);
      }
      // 补上播放与剧集入口
      for (const itObj of items) {
        const it = Json.optObj(itObj);
        if (it === null) continue;
        const sid = Json.optStr(it.series_id, '');
        const vid = Json.optStr(it.vid, '');
        it.stream_url = vid !== '' ? '/stream?vid=' + vid
          : '/stream?series_id=' + sid + '&ep=1';
        it.episodes_url = '/episodes?series_id=' + sid;
      }
      const m = Json.obj();
      m.genre = genre;
      m.name = Client.GENRE_NAMES[genre];
      m.count = items.length;
      m.items = items;
      if (hasMore || nextOffset > 0) {
        m.has_more = hasMore;
        m.next_offset = nextOffset;
      }
      Res.json(req, res, 200, m);
      return;
    }

    if (method === 'GET' && pathname === '/episodes') {
      const sid = q.series_id;
      if (sid === undefined || sid === null || sid === '') {
        Res.fail(req, res, 400, '缺少 series_id');
        return;
      }
      Res.json(req, res, 200, await Client.getEpisodes(sid));
      return;
    }

    if (method === 'GET' && pathname === '/seasons') {
      const sid = q.series_id;
      if (sid === undefined || sid === null || sid === '') {
        Res.fail(req, res, 400, '缺少 series_id');
        return;
      }
      // title 可选：传了则直接用它解析基础名；未传则自动从 /episodes 拉取剧名
      let title = q.title !== undefined && q.title !== null && q.title !== '' ? String(q.title) : '';
      if (title === '') {
        try {
          const detail = await Client.getEpisodes(sid);
          title = Json.optStr(detail === null || detail === undefined ? '' : (detail.meta && detail.meta.title), '');
        } catch (e) { /* 无法获取剧名时传空，findOtherSeasons 内部会返回空 seasons */ }
      }
      // copyright 可选：当前剧制作方，传入后只保留制作方一致的其他季
      const copyright = q.copyright !== undefined && q.copyright !== null
        ? String(q.copyright).trim() : '';
      // any=1 表示不限制作方（前端「查找更多」用），此时忽略 copyright
      const anyCopyright = Json.optBool(q.any, false);
      Res.json(req, res, 200,
        await Client.findOtherSeasons(sid, title, copyright, anyCopyright));
      return;
    }

    if (method === 'POST' && pathname === '/metrics/batch') {
      const payload = await readJson(req);
      const raw = Object.prototype.hasOwnProperty.call(payload, 'series_ids')
        ? payload.series_ids : payload.series_id;
      const ids = [];
      if (Array.isArray(raw)) {
        for (const o of raw) ids.push(String(o).trim());
      } else if (raw !== undefined && raw !== null && raw !== '') {
        const sp = Http.splitCsv(String(raw));
        if (sp !== null) ids.push(...sp);
      }
      const filtered = ids.filter((s) => s !== '');
      if (filtered.length === 0) {
        Res.fail(req, res, 400, 'series_ids 不能为空');
        return;
      }
      if (filtered.length > 200) {
        Res.fail(req, res, 400, 'series_ids 最多 200 个');
        return;
      }
      const r = await Client.getEpisodesBatch(filtered, Json.optInt(payload.batch_size, 20));
      const items = r[0];
      const rows = [];
      for (const sid of filtered) {
        if (Object.prototype.hasOwnProperty.call(items, sid)) rows.push(items[sid]);
      }
      const m = Json.obj();
      m.count = rows.length;
      m.items = rows;
      m.failed = r[1];
      Res.json(req, res, 200, m);
      return;
    }

    if (method === 'GET' && pathname === '/play') {
      const sid = q.series_id;
      if (sid === undefined || sid === null || sid === '') {
        Res.fail(req, res, 400, '缺少 series_id');
        return;
      }
      const meta = await Client.getEpisodes(sid);
      const eps = Json.optArr(meta.episodes);
      const want = parseRange(q.ep !== undefined ? q.ep : 'all', eps.length);

      const sel = [];
      for (const eObj of eps) {
        const e = Json.optObj(eObj);
        if (e !== null && want.has(Json.optLong(e.index, 0))) {
          sel.push(e);
        }
      }
      const out = [];
      for (const e of sel) {
        const vid = Json.optStr(e.vid, '');
        const info = await urlInfo(vid);
        const row = Json.obj();
        row.index = Json.optLong(e.index, 0);
        row.vid = vid;
        row.title = Json.optStr(e.title, '');
        row.duration = Json.optLong(e.duration, 0);
        row.encrypted_url = info.url;
        row.backup = info.backup;
        row.size = info.size;
        row.definition = info.definition;
        row.url_is_http = info.url_is_http;
        row.codec = info.codec;
        row.playable = info.playable;
        row.stream_url = '/stream?vid=' + vid;
        out.push(row);
      }
      const m = Json.obj();
      m.series_id = sid;
      m.title = Json.optStr((Json.optObj(meta.meta) || {}).title, '');
      m.note = 'encrypted_url 为上游直链（加密集为 CENC 密文）；'
        + '可播放用 stream_url（服务端纯离线解密）';
      m.episodes = out;
      Res.json(req, res, 200, m);
      return;
    }

    if (method === 'GET' && pathname === '/prewarm') {
      const vid = q.vid;
      if (vid === undefined || vid === null || vid === '') {
        Res.fail(req, res, 400, '需 vid');
        return;
      }
      const state = await Stream.prewarm(vid, q.quality !== undefined ? q.quality : 'best',
        q.native === '1' ? { allowBvc2: true, sourceOriginal: true } : undefined);
      const m = Json.obj();
      m.ok = true;
      m.vid = vid;
      m.state = state;
      Res.json(req, res, 200, m);
      return;
    }

    // ---- BVC2 转码（VVC → H.264，需环境有 ffmpeg，见 service/transcode.js）----
    // 前端在 /video_url 诊断出 bytevc2 后走这里：先 start（服务端后台
    // ensureDecrypted，BVC2-only 时内部自动转码），再轮询 status，
    // done 后正常走 /stream 播放——对 <video> 而言就是普通 H.264。
    const TRANSCODE_JOBS = (this.constructor.TRANSCODE_JOBS !== undefined)
      ? this.constructor.TRANSCODE_JOBS
      : (this.constructor.TRANSCODE_JOBS = new Map());

    if (method === 'POST' && pathname === '/transcode/start') {
      const payload = await readJson(req);
      const vid = Json.optStr(payload.vid, '');
      if (vid === '') {
        Res.fail(req, res, 400, '缺少 vid');
        return;
      }
      if (!Transcode.available()) {
        Res.fail(req, res, 503, '本环境没有可用的 ffmpeg，无法自动转码', 'code', 'NO_FFMPEG');
        return;
      }
      let job = TRANSCODE_JOBS.get(vid);
      if (job === undefined || job.state === 'failed') {
        job = { state: 'transcoding', error: null, at: Date.now() };
        TRANSCODE_JOBS.set(vid, job);
        Stream.ensureDecrypted(vid, 'best', {})
          .then(() => { job.state = 'done'; job.at = Date.now(); })
          .catch((e) => {
            job.state = 'failed';
            job.error = (e !== null && e !== undefined) ? errMsg(e) : '未知错误';
            Log.warn('BVC2 转码任务失败 ' + vid + '：' + job.error);
          });
      }
      Res.json(req, res, 200, { ok: true, vid, state: job.state });
      return;
    }

    if (method === 'GET' && pathname === '/transcode/status') {
      const vid = q.vid;
      if (vid === undefined || vid === null || vid === '') {
        Res.fail(req, res, 400, '缺少 vid');
        return;
      }
      const hit = Stream.cachedPath(vid, 'best');
      if (hit !== null && !Stream.isBvc2File(hit)) {
        Res.json(req, res, 200, { vid, state: 'done' });
        return;
      }
      const job = TRANSCODE_JOBS.get(vid);
      if (job !== undefined) {
        const m = { vid, state: job.state };
        if (job.error !== null) m.error = job.error;
        Res.json(req, res, 200, m);
        return;
      }
      Res.json(req, res, 200, { vid, state: 'idle' });
      return;
    }

    if (method === 'GET' && pathname === '/video_url') {
      const vid = q.vid;
      if (vid === undefined || vid === null || vid === '') {
        Res.fail(req, res, 400, '缺少 vid');
        return;
      }
      const info = await urlInfo(vid);
      if (info.url === null || info.url === undefined) {
        Res.fail(req, res, 404, '无直链');
        return;
      }
      const m = Json.obj();
      m.vid = vid;
      m.url = info.url;
      m.size = info.size;
      m.definition = info.definition;
      m.codec = info.codec;
      // playable=false 表示本集只有浏览器解不了的片源（ByteVC2/VVC），
      // 前端据此提示「下载后本地播放」，不要去设 <video>.src。
      m.playable = info.playable;
      m.detail = info.detail;
      Res.json(req, res, 200, m);
      return;
    }

    if (method === 'GET' && pathname === '/stream') {
      await this.handleStream(req, res, q);
      return;
    }

    if (method === 'GET' && pathname === '/img') {
      await handleImg(req, res, q);
      return;
    }

    // 旧接口墓碑：GET /download（同步下载单集）已移除，统一走下面的任务制接口。
    // 不显式拦一行的话，GET 请求会落到静态兜底、返回一份 HTML（状态码还是 200），
    // 旧客户端只会拿到「JSON 解析失败」，排查时看不出是接口没了。
    if (pathname === '/download') {
      Res.fail(req, res, 404, '接口已移除：单集下载请用 POST /download/task（start = end）');
      return;
    }

    // ---- 批量下载剧集（任务制）----
    // POST /download/task  启动任务：{series_id, start?, end?}，后台执行，立即返回任务快照
    // GET  /download/task?id=  查询进度：done/total/failed/status
    //
    // 单集下载也走这里（start === end）。下载不走同步直出：那样成品只能写进
    // 播放缓存 server/stream-cache（受 LRU 上限清理），回给用户的路径随时会被
    // 后续播放挤掉；任务制落盘在 download/<剧名>/第N集.mp4，不受缓存清理影响，
    // 还能在顶栏「⤓」里看到进度。
    if (pathname === '/download/task') {
      if (method === 'POST') {
        const payload = await readJson(req);
        const sid = payload.series_id !== undefined && payload.series_id !== null
          ? String(payload.series_id).trim() : '';
        if (sid === '') {
          Res.fail(req, res, 400, '缺少 series_id');
          return;
        }
        const startEp = intOrNull(payload.start);
        const endEp = intOrNull(payload.end);
        let t;
        try {
          t = await Download.start(sid, startEp, endEp);
        } catch (e) {
          Res.fail(req, res, 400, errText(e));
          return;
        }
        sendTask(req, res, t);
        return;
      }
      if (method === 'GET') {
        const id = q.id !== undefined ? q.id : '';
        const t = Download.get(String(id));
        if (t === null) {
          Res.fail(req, res, 404, '任务不存在或已过期');
          return;
        }
        sendTask(req, res, t);
        return;
      }
    }

    // POST /download/task/retry  重试任务里失败的剧集：{id, indexes?}
    //   indexes 省略 = 全部失败集；否则只重试给定的集号（必须都在失败列表里）。
    // 在原任务上继续跑（id 不变），前端进度卡片无需换行；每集最多手动重试
    // Download.MAX_RETRIES 次，防止无限重试。
    if (pathname === '/download/task/retry') {
      if (method !== 'POST') {
        Res.fail(req, res, 405, '请用 POST');
        return;
      }
      const payload = await readJson(req);
      const id = payload.id !== undefined && payload.id !== null
        ? String(payload.id).trim() : '';
      if (id === '') {
        Res.fail(req, res, 400, '缺少 id');
        return;
      }
      const indexes = Array.isArray(payload.indexes) ? payload.indexes : null;
      let t;
      try {
        t = await Download.retry(id, indexes);
      } catch (e) {
        Res.fail(req, res, 400, errText(e));
        return;
      }
      sendTask(req, res, t);
      return;
    }

    if (method === 'GET' && pathname === '/stats') {
      if (!this.checkAdmin(req, q)) {
        Res.fail(req, res, 401, '需要 admin_token');
        return;
      }
      const m = Json.obj();
      m.uptime_s = Math.floor((Date.now() - this.startTime) / 1000);
      m.requests = this.stats.requests;
      m.errors = this.stats.errors;
      m.risk = this.stats.risk;
      m.auth_fail = this.stats.authFail;
      m.cache_backend = 'memory';
      m.sign_backends = Server.signBackends();
      m.enabled_keys = this.keys.countEnabled();
      Res.json(req, res, 200, m);
      return;
    }

    // ---- 管理接口 ----
    if (pathname.startsWith('/admin/keys')) {
      if (!this.checkAdmin(req, q)) {
        Res.fail(req, res, 401, 'admin_token 无效');
        return;
      }
      if (method === 'GET' && pathname === '/admin/keys') {
        const m = Json.obj();
        m.keys = this.keys.list();
        m.enabled_count = this.keys.countEnabled();
        Res.json(req, res, 200, m);
        return;
      }
      if (method === 'POST' && pathname === '/admin/keys') {
        const note = q.note !== undefined ? q.note : '';
        const key = this.keys.generate(note);
        const m = Json.obj();
        m.ok = true;
        m.key = key;
        m.note = note;
        Res.json(req, res, 200, m);
        return;
      }
      if (method === 'POST' && pathname === '/admin/keys/revoke') {
        const k = q.key !== undefined ? q.key : '';
        const enable = q.enable === 'true';
        const m = Json.obj();
        m.ok = this.keys.revoke(k, enable);
        Res.json(req, res, 200, m);
        return;
      }
      if (method === 'DELETE' && pathname === '/admin/keys') {
        const m = Json.obj();
        m.ok = this.keys.delete(q.key !== undefined ? q.key : '');
        Res.json(req, res, 200, m);
        return;
      }
    }

    // GET 兜底：静态资源 / 404
    if (method === 'GET') {
      await Res.serveStatic(req, res, pathname, this.webDir);
      return;
    }
    Res.fail(req, res, 404, 'not found');
  }

  /**
   * 处理 /stream：定位集号 -> 确保解密 -> Range 串流。
   */
  async handleStream(req, res, q) {
    let vid = q.vid;
    let filename = null;
    const rec = Json.obj();
    rec.at = Date.now();
    rec.series = q.series_id !== undefined ? String(q.series_id) : '';
    rec.ep = q.ep !== undefined ? String(q.ep) : '';
    rec.vid = vid !== undefined && vid !== null ? String(vid) : '';
    rec.quality = q.quality !== undefined ? String(q.quality) : 'best';
    rec.native = q.native === '1';
    rec.norotate = q.norotate === '1';
    rec.ok = null;
    rec.err = '';
    RECENT_STREAMS.push(rec);
    if (RECENT_STREAMS.length > RECENT_MAX) RECENT_STREAMS.shift();

    if (vid === undefined || vid === null || vid === '') {
      const sid = q.series_id;
      if (sid === undefined || sid === null || sid === '') {
        Res.fail(req, res, 400, '需 series_id+ep 或 vid');
        return;
      }
      const meta = await Client.getEpisodes(sid);
      const epStr = q.ep !== undefined ? q.ep : '1';
      const idx = /^\d+$/.test(epStr) ? Number.parseInt(epStr, 10) : 1;
      let targetVid = null;
      let title = '';
      for (const eObj of Json.optArr(meta.episodes)) {
        const e = Json.optObj(eObj);
        if (e !== null && Json.optLong(e.index, 0) === idx) {
          targetVid = Json.optStr(e.vid, '');
          break;
        }
      }
      if (targetVid === null) {
        Res.fail(req, res, 404, '集号不存在');
        return;
      }
      vid = targetVid;
      rec.vid = String(vid);
      title = Json.optStr((Json.optObj(meta.meta) || {}).title, '');
      filename = Client.sanitize(title) + '_第'
        + String(idx).padStart(3, '0') + '集.mp4';
    }

    const quality = q.quality !== undefined ? q.quality : 'best';
    let file;
    try {
      // Native libmpv handles VVC directly. Use a separate original-source cache
      // and allow ByteVC2 without entering the browser's transcode fallback.
      const sOpts = {};
      if (q.native === '1') { sOpts.allowBvc2 = true; sOpts.sourceOriginal = true; }
      // 诊断对照实验：norotate=1 时坚持同一播放身份，用来复现上游空响应。
      if (q.norotate === '1') sOpts.noRotate = true;
      file = await Stream.ensureDecrypted(vid, quality,
        Object.keys(sOpts).length > 0 ? sOpts : undefined);
    } catch (e) {
      // 只有 BVC2 片源：浏览器解不了，但能下载。用 415 + 错误码把结论
      // 交给前端，让它给出「下载后本地播放」的引导，而不是笼统的 500。
      rec.ok = false;
      rec.err = String((e && e.code ? e.code + ' ' : '') + (e && e.message ? e.message : e)).slice(0, 200);
      if (e !== null && e !== undefined && e.code === 'BVC2_ONLY') {
        Res.fail(req, res, 415, e.message, 'code', 'BVC2_ONLY');
        return;
      }
      throw e;
    }
    if (filename === null) filename = vid + '.mp4';
    rec.ok = true;
    await Res.streamFile(req, res, file, vid, filename);
  }
}

/**
 * 单集取直链信息（url / size / definition / url_is_http）。
 *
 * 统一走 Stream.videoTrack（AppSource 的 b 域名 multi_video_model/v1 链路）。
 * 取不到时返回空对象（调用方按「无直链」处理），异常只记日志不外抛，
 * 避免一个坏集带垮整个 /play 列表。
 */
async function urlInfo(vid) {
  const info = Json.obj();
  if (vid === null || vid === undefined || vid === '') return info;
  try {
    // 放行 BVC2 只为了「诊断」：能拿到编码类型就能告诉前端为什么播不了；
    // 是否可用由 playable 字段表达，前端不会拿这个 url 去 <video> 播放。
    const t = await Stream.videoTrack(vid, 'best', { allowBvc2: true });
    if (t === null || t === undefined || t.url === null || t.url === undefined || t.url === '') {
      return info;
    }
    info.url = t.url;
    info.size = t.size;
    info.definition = t.definition;
    info.url_is_http = String(t.url).startsWith('http');
    info.codec = t.codec;
    info.playable = t.codec !== 'bytevc2';
    if (!info.playable) info.detail = Stream.bvc2OnlyMessage();
  } catch (e) {
    // 只有 BVC2：不是故障，是已知的编码不兼容，按 info 级别记录即可。
    if (e !== null && e !== undefined && e.code === 'BVC2_ONLY') {
      info.codec = 'bytevc2';
      info.playable = false;
      info.detail = e.message;
      return info;
    }
    // 同一句失败在整剧下载 / 批量预热时会刷几十遍，交给 Guard 节流：
    // 首次告警 + 每 60 秒最多一条汇总，其余只计数。
    Guard.warn('取直链失败 (' + vid + '): ' + (e && e.message ? e.message : e));
  }
  return info;
}

/**
 * 图片代理：红果封面常为 HEIC，浏览器不支持；此处透传。
 */
async function handleImg(req, res, q) {
  const raw = (q.url !== undefined ? q.url : '').trim();
  let uri;
  try {
    uri = new URL(raw);
  } catch (e) {
    Res.fail(req, res, 400, '图片 URL 非法');
    return;
  }
  const scheme = uri.protocol;
  const host = (uri.hostname || '').toLowerCase();
  let hostOk = false;
  for (const h of IMG_HOSTS) {
    if (host === h || host.endsWith('.' + h)) {
      hostOk = true;
      break;
    }
  }
  if ((scheme !== 'http:' && scheme !== 'https:') || !hostOk) {
    Res.fail(req, res, 400, '图片域名不允许');
    return;
  }
  const hit = imgCacheGet(raw);
  if (hit !== null) {
    Res.send(req, res, 200, hit, Res.headers('image/jpeg', 'max-age=86400'));
    return;
  }
  try {
    const r = await Http.send({
      url: raw,
      method: 'GET',
      headers: { 'user-agent': 'Mozilla/5.0' },
      timeoutMs: 30000,
    });
    if (!r.ok()) {
      Res.fail(req, res, 404, '图片读取失败 HTTP ' + r.status);
      return;
    }
    let ct = r.header('content-type');
    if (ct === null || ct === undefined) ct = 'image/jpeg';
    ct = ct.toLowerCase();
    const data = r.body;
    imgCachePut(raw, data);
    Res.send(req, res, 200, data, Res.headers(
      ct.includes('heic') ? 'image/jpeg' : ct, 'max-age=86400'));
  } catch (e) {
    Res.fail(req, res, 404, '图片读取失败: ' + (e && e.message ? e.message : e));
  }
}

/** 解析集号参数：'1' / '1-10' / 'all' -> 集号集合。 */
function parseRange(ep, total) {
  const out = new Set();
  if (ep === null || ep === undefined || ep === '' || ep === 'all') {
    for (let i = 1; i <= total; i++) out.add(i);
    return out;
  }
  const m = /^(\d+)-(\d+)$/.exec(ep);
  if (m) {
    const a = Number.parseInt(m[1], 10);
    const b = Number.parseInt(m[2], 10);
    for (let i = a; i <= b; i++) out.add(i);
    return out;
  }
  if (/^\d+$/.test(ep)) {
    out.add(Number.parseInt(ep, 10));
  }
  return out;
}

/** 读取并解析 JSON 请求体。 */
function readJson(req) {
  return new Promise((resolve, reject) => {
    const chunks = [];
    let total = 0;
    req.on('data', (c) => {
      total += c.length;
      if (total > 1000000) {
        reject(new Error('body 过大'));
        req.destroy();
        return;
      }
      chunks.push(c);
    });
    req.on('end', () => {
      const body = Buffer.concat(chunks);
      if (body.length === 0) {
        resolve(Json.obj());
        return;
      }
      try {
        resolve(Json.parseObject(body.toString()));
      } catch (e) {
        reject(e);
      }
    });
    req.on('error', reject);
  });
}

/** 取请求头的首个值；缺失返回 null。 */
function header(req, name) {
  const v = req.headers ? req.headers[String(name).toLowerCase()] : undefined;
  if (v === undefined || v === null) return null;
  if (Array.isArray(v)) return v.length > 0 ? v[0] : null;
  return String(v);
}

/** 取第一个非空字符串（分享文案兼容 text / url / link / q 等参数名）。 */
function firstText(...vals) {
  for (const v of vals) {
    if (v !== undefined && v !== null && String(v).trim() !== '') return String(v).trim();
  }
  return '';
}

/** 把请求体/参数里的集号转成整数；缺失或非法返回 null（调用方按「不限制」处理）。 */
function intOrNull(v) {
  if (v === undefined || v === null || v === '') return null;
  const n = Number.parseInt(String(v), 10);
  return Number.isNaN(n) ? null : n;
}

/**
 * 解析可选的整数查询参数，非法值回落到默认值。
 *
 * 为什么不直接用 Number.parseInt：非法输入会得到 NaN，NaN 一路传进
 * 分页/切片逻辑后循环条件恒假，接口静默返回 200 + 空列表 ——
 * 「我传了参数却没数据」比 400 难排查得多。这里统一兜成默认值。
 */
function intParam(q, name, def) {
  const raw = q[name];
  if (raw === undefined || raw === null || raw === '') return def;
  const n = Number.parseInt(String(raw), 10);
  return Number.isNaN(n) ? def : n;
}

/** 解析重复使用的 `seen` 参数（逗号串）为 id 数组；缺省返回 null。 */
function seenParam(q) {
  const raw = q.seen;
  if (raw === undefined || raw === null || raw === '') return null;
  const out = [];
  for (const s of raw.split(',')) {
    const t = s.trim();
    if (t !== '') out.push(t);
  }
  return out.length > 0 ? out : null;
}

/** 分页响应体：统一带上 has_more / next_offset，避免各路由各写一套。 */
function pagedBody(target, page) {
  target.count = page.items.length;
  target.items = page.items;
  target.has_more = page.hasMore;
  target.next_offset = page.nextSkip;
  return target;
}

/** 取异常文案（用于 400 响应）。 */
function errText(e) {
  return String(e && e.message !== undefined ? e.message : e);
}

/** 下载任务响应体：{ok, task}。三处路由（创建 / 查询 / 重试）共用。 */
function sendTask(req, res, t) {
  const m = Json.obj();
  m.ok = true;
  m.task = Download.snapshot(t);
  Res.json(req, res, 200, m);
}

module.exports = { Server };

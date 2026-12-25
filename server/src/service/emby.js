'use strict';
/**
 * Emby 联动：媒体库入库、单并发同步队列、定时增量同步、播放失败记录、Emby 刷新通知。
 *
 * 状态持久化在 server/config/emby.json：
 *   - token           给 Emby 播放路由 /v/<token>/<vid>.mp4 使用的随机令牌
 *   - tracked         已入库的剧（folder/file_base/episode_count/last_sync_at/last_error/...）
 *   - tasks           最近任务（排队 / 进行中 / 完成 / 失败），管理员页轮询查看
 *   - recent_play_errors  /v 播放失败记录（如 BVC2_ONLY）
 */

const crypto = require('crypto');
const fs = require('fs');
const path = require('path');
const Client = require('./client');
const Library = require('./emby-library');
const SeasonUtil = require('../util/season');
const Log = require('../util/log');

const STATE_FILE = path.join('server', 'config', 'emby.json');
const MAX_TASKS = 80;
const MAX_PLAY_ERRORS = 30;

class EmbyError extends Error {
  constructor(status, detail) {
    super(detail);
    this.name = 'EmbyError';
    this.status = status || 400;
  }
}

function nowIso() { return new Date().toISOString(); }
function sleep(ms) { return new Promise((r) => setTimeout(r, ms)); }
function sha256(s) { return crypto.createHash('sha256').update(String(s)).digest(); }
function safeEqual(a, b) {
  const A = sha256(a); const B = sha256(b);
  return crypto.timingSafeEqual(A, B);
}

function writeFileAtomic(file, text) {
  const dir = path.dirname(file);
  fs.mkdirSync(dir, { recursive: true });
  const tmp = file + '.tmp-' + process.pid + '-' + crypto.randomBytes(4).toString('hex');
  fs.writeFileSync(tmp, text);
  fs.renameSync(tmp, file);
}

class EmbyService {
  constructor() {
    this.libraryDir = path.resolve(process.env.EMBY_LIBRARY_DIR || path.join(process.cwd(), 'library'));
    this.quality = (process.env.EMBY_QUALITY || '1080p').trim() || '1080p';
    this.envStreamBase = (process.env.EMBY_STREAM_BASE_URL || '').trim().replace(/\/+$/, '');
    const iv = process.env.EMBY_SYNC_INTERVAL_MIN;
    const n = iv !== undefined && iv !== '' ? Number(iv) : 360;
    this.syncIntervalMin = Number.isFinite(n) && n > 0 ? n : 0;
    this.embyUrl = (process.env.EMBY_URL || '').trim().replace(/\/+$/, '');
    this.embyApiKey = (process.env.EMBY_API_KEY || '').trim();

    this.state = {
      schema_version: 3,
      token: '',
      tracked: {},
      tasks: [],
      recent_play_errors: [],
      stream_base_url: '',
      last_sync_at: '',
      last_emby_notify: null,
    };
    this._needsMigration = false;
    this._queue = [];
    this._running = false;
    this._currentId = '';
    this._timer = null;
    this._load();
  }

  // ==================== 持久化 ====================

  _load() {
    let loaded = false;
    try {
      if (fs.existsSync(STATE_FILE)) {
        const raw = JSON.parse(fs.readFileSync(STATE_FILE, 'utf8'));
        if (raw && typeof raw === 'object') {
          loaded = true;
          const rawVer = Number(raw.schema_version) || 0;
          Object.assign(this.state, raw);
          if (rawVer < 3) {
            // <2：旧版每季独立目录；2：1.6.0 初版分组（可能把同名不同制作方的剧误并）
            // 统一在启动后自动重算分组、重建目录
            const hasTracked = !!(raw.tracked && Object.keys(raw.tracked).length);
            this.state.schema_version = rawVer;
            this._needsMigration = hasTracked;
          } else {
            this.state.schema_version = 3;
          }
        }
      }
    } catch (e) {
      Log.warn('读取 Emby 状态失败，使用空状态: ' + (e && e.message ? e.message : e));
    }
    if (!loaded) this.state.schema_version = 3;
    if (!this.state.tracked || typeof this.state.tracked !== 'object' || Array.isArray(this.state.tracked)) this.state.tracked = {};
    if (!Array.isArray(this.state.tasks)) this.state.tasks = [];
    if (!Array.isArray(this.state.recent_play_errors)) this.state.recent_play_errors = [];
    if (!/^[a-f0-9]{48}$/.test(String(this.state.token || ''))) {
      this.state.token = crypto.randomBytes(24).toString('hex');
    }
    // 上次退出时还没跑完的任务标记为中断；不自动重跑，管理员可在页面上重试
    for (const t of this.state.tasks) {
      if (t.status === 'running') {
        t.status = 'failed';
        t.error = '服务重启，任务中断，请重试';
        t.finished_at = t.finished_at || nowIso();
        t.message = '已中断';
      }
    }
    this._save();
  }

  _save() {
    try {
      writeFileAtomic(STATE_FILE, JSON.stringify(this.state, null, 2));
    } catch (e) {
      Log.warn('写入 Emby 状态失败: ' + (e && e.message ? e.message : e));
    }
  }

  // ==================== 基础信息 ====================

  effectiveStreamBase() {
    return this.envStreamBase || this.state.stream_base_url || '';
  }

  _pickStreamBase(baseUrl) {
    if (this.envStreamBase) return this.envStreamBase;
    if (!this.state.stream_base_url && baseUrl) {
      this.state.stream_base_url = String(baseUrl).replace(/\/+$/, '');
      this._save();
    }
    return this.effectiveStreamBase();
  }

  validateStreamToken(token) {
    const t = String(token || '');
    if (!/^[a-f0-9]{48}$/.test(t)) return false;
    return safeEqual(t, this.state.token);
  }

  logPlayError(vid, status, detail, code) {
    const item = {
      at: nowIso(), vid: String(vid || ''), status: Number(status) || 0,
      detail: String(detail || '').slice(0, 300), code: String(code || ''),
    };
    Log.warn(`Emby 播放失败：vid=${item.vid} status=${item.status} ${item.detail}`);
    this.state.recent_play_errors.unshift(item);
    if (this.state.recent_play_errors.length > MAX_PLAY_ERRORS) {
      this.state.recent_play_errors.length = MAX_PLAY_ERRORS;
    }
    this._save();
  }

  _publicEntry(e) {
    return {
      series_id: e.series_id,
      title: e.title,
      folder: e.folder,
      status: e.status,
      episode_count: e.episode_count,
      last_sync_at: e.last_sync_at,
      last_error: e.last_error,
      added_at: e.added_at,
      added_by: e.added_by || '',
      categories: e.categories || [],
      abstract: e.abstract || '',
      cover: e.cover || '',
      group_id: e.group_id || '',
      base_title: e.base_title || '',
      season: Number(e.season) || 1,
      copyright: e.copyright || '',
    };
  }

  _newEntry(sid, meta, addedBy) {
    const title = String((meta && meta.title) || sid);
    return {
      series_id: String(sid),
      title,
      original_title: title,
      folder: (Library.sanitizeName(title, 60) || String(sid)) + ' [' + sid + ']',
      file_base: Library.sanitizeName(title, 40) || String(sid),
      status: (meta && meta.status) || '',
      episode_count: 0,
      last_sync_at: '',
      last_error: '',
      added_at: nowIso(),
      added_by: addedBy || '',
      categories: [],
      abstract: '',
      cover: '',
      copyright: (meta && meta.copyright) || '',
      group_id: '',
      base_title: title,
      season: 1,
    };
  }

  /** 生成多组搜索词：完整剧名搜不到时，用标点切出的前半段/去标点名/短前缀兜底。 */
  _copyrightQueries(title) {
    const out = [];
    const push = (s) => {
      const v = String(s === null || s === undefined ? '' : s).normalize('NFKC')
        .replace(/\s+/g, ' ').trim();
      if (v.length >= 2 && !out.includes(v)) out.push(v);
    };
    const t = String(title || '').trim();
    push(t);
    let base = t;
    try { base = String(SeasonUtil.parseSeason(t).base || t); } catch (e) { /* ignore */ }
    push(base);
    // 例：「两万年修仙满级回现代，我让全家横着走」整名搜索排名靠后，前半段才是有效关键词
    for (const src of [base, t]) {
      const seg = String(src || '').split(/[，,。.!！?？:：;；、\/|()（）\[\]【】《》"'“”‘’\s]+/)
        .map((x) => x.trim()).filter(Boolean)[0];
      if (seg && seg.length >= 4) push(seg);
    }
    try {
      const norm = SeasonUtil.normalizeTitle(base);
      if (norm && norm.length >= 4) push(norm);
    } catch (e) { /* ignore */ }
    const compact = String(base || '').replace(/\s+/g, '');
    if (compact.length > 14) {
      push(compact.slice(0, 12));
      push(compact.slice(0, 10));
      push(compact.slice(0, 8));
    }
    return out.slice(0, 8);
  }

  /**
   * 分集详情接口通常不返回制作方(copyright)，从搜索结果里按 series_id 反查。
   * copyright 用来区分「同名但不同制作方」的剧，避免被误合并成同一部剧。
   */
  async _lookupCopyright(sid, title) {
    for (const q of this._copyrightQueries(title)) {
      try {
        const rs = await Client.search(q, 20);
        for (const r of rs) {
          if (String(r && r.series_id) === String(sid)) {
            const cp = String((r && r.copyright) || '').trim();
            if (cp) return cp;
          }
        }
      } catch (e) {
        Log.warn('反查制作方失败 (' + sid + ' / ' + q + ')：' + (e && e.message ? e.message : e));
      }
    }
    return '';
  }

  /**
   * 解析一部剧所属的「同剧季组」：按基础名 + 制作方(copyright) 分组，
   * 季号与基础名来自上游 /seasons 逻辑（parseSeason + 关联搜索）。
   * 制作方未知时不与其他剧合并（组 key 带上 series_id），宁可不合并也不能认错。
   */
  async _resolveGroup(sid, detail, entry) {
    const meta = (detail && detail.meta) || {};
    const title = String(meta.title || entry.title || sid).trim();
    let copyright = String(meta.copyright || entry.copyright || '').trim();
    if (!copyright) {
      copyright = await this._lookupCopyright(sid, title);
      if (copyright) entry.copyright = copyright;
    }
    let parsed = { base: title, season: 1 };
    try { parsed = SeasonUtil.parseSeason(title); } catch (e) { /* ignore */ }
    let grp = null;
    if (copyright) {
      try {
        grp = await Client.findOtherSeasons(sid, title, copyright, false);
      } catch (e) {
        Log.warn('查询关联季失败（按单季处理）(' + sid + ')：' + (e && e.message ? e.message : e));
      }
    }
    // 统一做 NFKC 规范化：不同季的剧名标点（全角/半角逗号等）会不一致，
    // 否则同组会算出两个只差标点的目录名。
    const baseTitle = (String((grp && grp.base_title) || parsed.base || title || sid)
      .normalize('NFKC').replace(/\s+/g, ' ').trim()) || String(sid);
    let season = Number(grp && grp.season);
    if (!Number.isFinite(season) || season < 1 || season > 99) season = Number(parsed.season) || 1;
    if (!Number.isFinite(season) || season < 1 || season > 99) season = 1;
    season = Math.trunc(season);
    const norm = SeasonUtil.normalizeTitle(baseTitle);
    let groupKey;
    if (!copyright) {
      // 制作方未知：独占一个组，绝不与同名但可能不同制作方的剧凑成多季
      groupKey = crypto.createHash('sha1').update(norm + '|__unknown__|' + String(sid)).digest('hex').slice(0, 8);
      Log.warn(`无法确定《${title}》(${sid}) 的制作方，暂按单季独立入库（不与其他季合并）`);
    } else {
      groupKey = crypto.createHash('sha1').update(norm + '|' + copyright).digest('hex').slice(0, 8);
      // 同制作方同名且同季号的异常重复：单独成组，避免两个季互相覆盖同名文件
      const conflict = Object.values(this.state.tracked).some((e) => e.series_id !== String(sid)
        && e.group_id === 'grp-' + groupKey && Number(e.season) === season);
      if (conflict) {
        groupKey = crypto.createHash('sha1').update(norm + '|' + copyright + '|' + String(sid)).digest('hex').slice(0, 8);
      }
    }
    return {
      baseTitle,
      season,
      copyright,
      groupId: 'grp-' + groupKey,
      folder: (Library.sanitizeName(baseTitle, 60) || String(sid)) + ' [grp-' + groupKey + ']',
      fileBase: Library.sanitizeName(baseTitle, 40) || String(sid),
    };
  }

  /** 旧目录（每季一个独立剧目录）迁移到同剧目录后清理；仍被其它条目引用则保留。 */
  _removeOldFolder(oldFolder, newFolder) {
    if (!oldFolder || oldFolder === newFolder) return;
    for (const e of Object.values(this.state.tracked)) {
      if (e.folder === oldFolder) return;
    }
    const dir = path.join(this.libraryDir, oldFolder);
    const rel = path.relative(this.libraryDir, dir);
    if (!rel || rel.startsWith('..') || path.isAbsolute(rel)) return;
    try {
      if (fs.existsSync(dir)) {
        fs.rmSync(dir, { recursive: true, force: true });
        Log.info('已清理旧 Emby 目录：' + oldFolder);
      }
    } catch (e) {
      Log.warn('清理旧 Emby 目录失败 ' + oldFolder + '：' + (e && e.message ? e.message : e));
    }
  }

  /** 给「加入 Emby」弹窗用：列出当前剧所属的同剧所有季（含季号与是否已入库）。 */
  async seasonsFor(sid) {
    const id = String(sid || '').trim();
    if (!/^\d{1,30}$/.test(id)) throw new EmbyError(400, 'series_id 必须是数字');
    const entry = this.state.tracked[id] || null;
    let detail = null;
    let title = entry ? (entry.title || '') : '';
    let copyright = entry ? (entry.copyright || '') : '';
    if (!entry || !copyright) {
      try {
        detail = await Client.getEpisodes(id);
        const meta = (detail && detail.meta) || {};
        if (!title) title = meta.title || '';
        if (!copyright) copyright = meta.copyright || '';
      } catch (e) {
        if (!entry) throw e;
      }
    }
    if (!copyright) {
      copyright = await this._lookupCopyright(id, title);
      if (copyright && entry && !entry.copyright) { entry.copyright = copyright; this._save(); }
    }
    let parsed = { base: title, season: 1 };
    try { parsed = SeasonUtil.parseSeason(title); } catch (e) { /* ignore */ }
    // 制作方未知时不查/不合并其他季：同名不同制作方的剧会被错误认成同一部
    const grp = copyright ? await Client.findOtherSeasons(id, title, copyright, false) : null;
    const curSeason = Math.max(1, Math.trunc(Number((grp && grp.season) || parsed.season) || 1));
    const baseTitle = (String((grp && grp.base_title) || parsed.base || title || id).normalize('NFKC')
      .replace(/\s+/g, ' ').trim()) || String(id);
    const baseNorm = SeasonUtil.normalizeTitle(baseTitle);
    let curCount = entry ? Number(entry.episode_count) || 0 : 0;
    if (detail) {
      curCount = (detail.episodes || []).length || curCount
        || Number((detail.meta || {}).episode_cnt) || 0;
    }
    const list = [{
      series_id: id,
      title,
      season: curSeason,
      episode_cnt: curCount,
      copyright: copyright || (grp && grp.copyright) || '',
      cover: entry ? (entry.cover || '') : String(((detail || {}).meta || {}).cover || ''),
      current: true,
      tracked: !!entry,
    }];
    for (const s of ((grp && grp.seasons) || [])) {
      const rid = String(s.series_id || '');
      if (!rid || rid === id || list.some((x) => x.series_id === rid)) continue;
      // 只保留同一基础名的季，并再次校验制作方（防止上游 copyright 缺失时混入同名他剧）
      const sBase = String((SeasonUtil.parseSeason(s.title || '').base) || s.title || '');
      if (SeasonUtil.normalizeTitle(sBase) !== baseNorm) continue;
      const sCp = String(s.copyright || '').trim();
      if (copyright && sCp && !Client.copyrightMatches(copyright, sCp)) continue;
      list.push({
        series_id: rid,
        title: s.title || '',
        season: Math.max(1, Math.trunc(Number(s.season) || 1)),
        episode_cnt: Number(s.episode_cnt) || 0,
        copyright: s.copyright || copyright || (grp && grp.copyright) || '',
        cover: s.cover || '',
        current: false,
        tracked: !!this.state.tracked[rid],
      });
    }
    list.sort((a, b) => a.season - b.season || (b.current ? 1 : 0) - (a.current ? 1 : 0));
    return {
      series_id: id,
      base_title: baseTitle,
      copyright: (grp && grp.copyright) || copyright || '',
      season: curSeason,
      seasons: list,
    };
  }

  _seriesDir(entry) {
    return path.join(this.libraryDir, entry.folder);
  }

  // ==================== 队列 / 任务 ====================

  _activeTask(type, sid) {
    return this.state.tasks.find((t) => (t.status === 'queued' || t.status === 'running')
      && (type ? t.type === type : true) && (sid === undefined ? true : t.series_id === sid)) || null;
  }

  _newTask(type, fields) {
    const f = fields || {};
    const t = {
      id: crypto.randomBytes(6).toString('hex'),
      type,
      series_id: f.series_id ? String(f.series_id) : '',
      series_ids: Array.isArray(f.series_ids) ? f.series_ids.map((x) => String(x)) : (f.series_id ? [String(f.series_id)] : []),
      title: f.title || '',
      status: 'queued',
      message: '排队中',
      error: '',
      progress: { total: 0, done: 0, written: 0 },
      force: f.force === true,
      delete_files: f.delete_files === true,
      periodic: f.periodic === true,
      series_titles: (f.series_titles && typeof f.series_titles === 'object' && !Array.isArray(f.series_titles)) ? f.series_titles : {},
      created_by: f.created_by || '',
      created_at: nowIso(),
      updated_at: nowIso(),
      started_at: '',
      finished_at: '',
    };
    this.state.tasks.unshift(t);
    if (this.state.tasks.length > MAX_TASKS) {
      // 只裁掉最旧的已结束任务，保留排队/进行中的
      for (let i = this.state.tasks.length - 1; i >= 0 && this.state.tasks.length > MAX_TASKS; i--) {
        const st = this.state.tasks[i].status;
        if (st === 'done' || st === 'failed') this.state.tasks.splice(i, 1);
      }
    }
    this._queue.push(t.id);
    this._save();
    this._pump();
    return t;
  }

  findTask(id) {
    return this.state.tasks.find((t) => t.id === String(id)) || null;
  }

  _pump() {
    if (this._running) return;
    const id = this._queue.shift();
    if (!id) return;
    const task = this.findTask(id);
    if (!task) { this._pump(); return; }
    this._running = true;
    this._currentId = task.id;
    task.status = 'running';
    task.started_at = nowIso();
    task.message = '执行中';
    task.error = '';
    this._save();
    this._runTask(task).then(async (res) => {
      task.status = 'done';
      task.finished_at = nowIso();
      task.message = (res && res.message) || '完成';
      if (res && res.progress) task.progress = res.progress;
      this._save();
      if (res && res.changed) await this._notifyEmby();
    }).catch((e) => {
      task.status = 'failed';
      task.finished_at = nowIso();
      task.error = String(e && e.message ? e.message : e);
      task.message = '失败';
      this._save();
      Log.warn(`Emby 任务失败 [${task.type}] ${task.series_id || ''}: ${task.error}`);
    }).finally(() => {
      this._running = false;
      this._currentId = '';
      this._save();
      this._pump();
    });
  }

  async _syncDetail(entry, task, res, prefetchedDetail) {
    const detail = prefetchedDetail || await Client.getEpisodes(entry.series_id);
    const streamBase = this._pickStreamBase(res && res.baseUrl);
    const oldFolder = entry.folder || '';
    // 计算同剧分组：基础名 + 制作方 → 同一剧目录；上游 /seasons 给出季号
    const group = await this._resolveGroup(entry.series_id, detail, entry);
    entry.group_id = group.groupId;
    entry.base_title = group.baseTitle;
    entry.season = group.season;
    entry.copyright = group.copyright;
    entry.folder = group.folder;
    entry.file_base = group.fileBase;
    // 整剧入库任务标题保持为整部剧的基础名（不被某一季标题覆盖）；其它任务沿用单剧标题
    if (task.type !== 'add_show') task.title = entry.title || task.title;
    const onProgress = (p) => {
      task.updated_at = nowIso();
      if (typeof res.onProgress === 'function') {
        res.onProgress(p);
      } else {
        task.progress = { total: p.total, done: p.done, written: p.written };
      }
      if (p.done !== undefined && (p.done % 30 === 0 || p.done === p.total)) this._save();
    };
    const writes = await Library.writeSeries(entry, detail, {
      libraryDir: this.libraryDir,
      token: this.state.token,
      streamBase,
      onProgress,
    });
    entry.last_sync_at = nowIso();
    entry.last_error = '';
    this.state.last_sync_at = entry.last_sync_at;
    task.updated_at = nowIso();
    if (task.progress && task.progress.seasons_total === undefined) {
      task.progress.total = entry.episode_count;
      task.progress.done = entry.episode_count;
    }
    this._save();
    // 从旧的「每季独立目录」迁移到同剧目录后，清理旧目录
    this._removeOldFolder(oldFolder, entry.folder);
    return writes;
  }

  async _runTask(task) {
    const baseUrl = '';
    const type = task.type;
    if (type === 'add_show') {
      let roots = Array.isArray(task.series_ids) ? task.series_ids.map(String) : [];
      if (!roots.length && task.series_id) roots = [String(task.series_id)];
      roots = [...new Set(roots.filter(Boolean))];
      const pending = [];
      const skipped = [];
      const failures = [];
      let writesTotal = 0;

      task.updated_at = nowIso();
      task.progress = { seasons_total: 0, seasons_done: 0, episodes_total: 0, episodes_done: 0, written: 0, phase: 'resolving' };

      // 第 1 步：逐个根剧解析「同剧所有季」（异步在 worker 里做，点击按钮不会卡在网络请求上）
      for (let ri = 0; ri < roots.length; ri++) {
        const root = roots[ri];
        if (!root || this.state.tracked[root]) { skipped.push(root); continue; }
        task.message = `解析《${task.title || (task.series_titles && task.series_titles[root]) || root}》的季信息（${ri + 1}/${roots.length}）`;
        task.updated_at = nowIso();
        this._save();
        let info = null;
        try {
          info = await this.seasonsFor(root);
        } catch (e) {
          const msg = String(e && e.message ? e.message : e);
          failures.push({ series_id: root, title: (task.series_titles && task.series_titles[root]) || root, season: 0, error: msg });
          Log.warn(`整剧入库：解析 ${root} 的季信息失败：${msg}`);
          continue;
        }
        const baseTitle = String((info && info.base_title) || task.title || root);
        if (roots.length === 1 && !task.title) task.title = baseTitle;
        for (const s of ((info && info.seasons) || [])) {
          const sid = String(s.series_id || '');
          if (!sid) continue;
          if (pending.some((x) => x.sid === sid)) continue;
          if (this.state.tracked[sid]) { skipped.push(sid); continue; }
          pending.push({ sid, season: Number(s.season) || 1, title: s.title || '', baseTitle, episode_cnt: Number(s.episode_cnt) || 0 });
        }
        if (ri < roots.length - 1) await sleep(200);
      }

      const total = pending.length;
      const totalEpisodes = pending.reduce((n, x) => n + (Number(x.episode_cnt) || 0), 0);
      let processed = 0;
      let completedEpisodes = 0;
      task.progress = {
        seasons_total: total, seasons_done: 0,
        episodes_total: totalEpisodes, episodes_done: 0,
        written: 0, phase: 'adding',
        current_season: 0, current_episodes_total: 0, current_episodes_done: 0,
      };
      task.updated_at = nowIso();
      this._save();
      if (!pending.length) {
        const msg = skipped.length ? `所选的剧已全部入库（跳过 ${skipped.length} 项）` : '没有可加入的季';
        return { changed: false, message: msg, progress: task.progress };
      }

      // 第 2 步：逐季入库（每季写入同一剧目录的 Season 0N/），并把整剧总进度持续写入任务
      for (let i = 0; i < pending.length; i++) {
        const item = pending[i];
        const sid = item.sid;
        if (this.state.tracked[sid]) { skipped.push(sid); processed++; task.progress.seasons_done = processed; continue; }
        if (roots.length === 1) task.title = item.baseTitle || task.title;
        task.message = `正在加入《${item.baseTitle}》第 ${item.season} 季（第 ${i + 1}/${total} 季）`;
        task.progress.current_season = item.season;
        task.progress.current_episodes_total = Number(item.episode_cnt) || 0;
        task.progress.current_episodes_done = 0;
        task.updated_at = nowIso();
        this._save();
        let entry = null;
        try {
          const detail = await Client.getEpisodes(sid);
          const meta = (detail && detail.meta) || {};
          entry = this._newEntry(sid, meta, task.created_by);
          this.state.tracked[sid] = entry;
          const writes = await this._syncDetail(entry, task, {
            baseUrl: '',
            onProgress: (p) => {
              task.progress.current_episodes_done = p.done;
              task.progress.current_episodes_total = p.total;
              task.progress.episodes_done = completedEpisodes + p.done;
              if (!totalEpisodes) task.progress.episodes_total = completedEpisodes + p.total;
              task.progress.written = writesTotal + p.written;
              task.updated_at = nowIso();
            },
          }, detail);
          writesTotal += writes;
          completedEpisodes += Number(entry.episode_count || item.episode_cnt) || 0;
        } catch (e) {
          const msg = String(e && e.message ? e.message : e);
          if (entry && this.state.tracked[sid]) {
            entry.last_error = '入库失败：' + msg;
          }
          failures.push({ series_id: sid, title: item.title || '', season: item.season, error: msg });
          Log.warn(`整剧入库：第 ${item.season} 季 ${sid} 失败：${msg}`);
        }
        processed++;
        task.progress.seasons_done = processed;
        task.progress.episodes_done = Math.max(task.progress.episodes_done || 0, completedEpisodes);
        task.progress.current_episodes_done = 0;
        task.progress.written = writesTotal;
        task.progress.phase = 'adding';
        task.updated_at = nowIso();
        this._save();
        if (i < pending.length - 1) await sleep(250);
      }

      const addedCount = total - failures.length;
      const parts = [];
      parts.push(`新增 ${addedCount} 季`);
      if (skipped.length) parts.push(`跳过已入库 ${skipped.length} 项`);
      if (failures.length) parts.push(`失败 ${failures.length} 项（${failures.map((f) => (f.title || f.series_id)).join('、')}）`);
      const label = roots.length > 1 ? `批量入库（${roots.length} 部）` : (task.title || '整剧入库');
      task.progress.phase = 'done';
      if (!totalEpisodes) task.progress.episodes_total = completedEpisodes;
      return {
        changed: writesTotal > 0,
        message: `${label}：${parts.join('，')}`,
        progress: task.progress,
      };
    }
    if (type === 'add') {
      const sid = task.series_id;
      let entry = this.state.tracked[sid];
      let detailProbe = null;
      try {
        if (!entry) {
          detailProbe = await Client.getEpisodes(sid);
          const meta = (detailProbe && detailProbe.meta) || {};
          entry = this._newEntry(sid, meta, task.created_by);
          this.state.tracked[sid] = entry;
          task.title = entry.title;
          this._save();
        }
        const writes = await this._syncDetail(entry, task, { baseUrl }, detailProbe);
        entry.last_error = '';
        this._save();
        return {
          changed: writes > 0,
          message: `${entry.title}：${entry.episode_count} 集，更新 ${writes} 个文件`,
          progress: { total: entry.episode_count, done: entry.episode_count, written: writes },
        };
      } catch (e) {
        if (entry) {
          entry.last_error = '入库失败：' + (e && e.message ? e.message : e);
          this._save();
        } else if (!detailProbe) {
          // 连分集都拉不到：不留下空记录
          delete this.state.tracked[sid];
          this._save();
        }
        throw e;
      }
    }
    if (type === 'sync') {
      const entry = this.state.tracked[task.series_id];
      if (!entry) throw new EmbyError(404, '该剧不在 Emby 媒体库中');
      try {
        const writes = await this._syncDetail(entry, task, { baseUrl });
        entry.last_error = '';
        this._save();
        return {
          changed: writes > 0,
          message: `${entry.title}：${entry.episode_count} 集，更新 ${writes} 个文件`,
          progress: { total: entry.episode_count, done: entry.episode_count, written: writes },
        };
      } catch (e) {
        entry.last_error = '同步失败：' + (e && e.message ? e.message : e);
        this._save();
        throw e;
      }
    }
    if (type === 'sync_all') {
      const ids = Object.keys(this.state.tracked);
      if (!ids.length) return { changed: false, message: '还没有已入库的剧', progress: task.progress };
      const failures = [];
      const skipped = [];
      let totalWrites = 0;
      let idx = 0;
      for (const sid of ids) {
        const entry = this.state.tracked[sid];
        if (!entry) continue;
        if (!task.force && entry.status === '完结' && entry.last_sync_at) { skipped.push(sid); continue; }
        idx++;
        task.message = `正在同步 ${entry.title}（${idx}/${ids.length}）`;
        task.progress = { total: 0, done: 0, written: 0 };
        this._save();
        try {
          const writes = await this._syncDetail(entry, task, { baseUrl });
          totalWrites += writes;
        } catch (e) {
          entry.last_error = '同步失败：' + (e && e.message ? e.message : e);
          failures.push(entry.title || sid);
          this._save();
        }
        if (sid !== ids[ids.length - 1]) await sleep(250);
      }
      this._save();
      const parts = [`处理 ${ids.length} 部`, `更新 ${totalWrites} 个文件`];
      if (skipped.length) parts.push(`跳过已完结 ${skipped.length} 部`);
      if (failures.length) parts.push(`失败 ${failures.length} 部（${failures.join('、')}）`);
      return {
        changed: totalWrites > 0,
        message: parts.join('，'),
        progress: { total: task.progress.total, done: task.progress.done, written: totalWrites },
      };
    }
    if (type === 'remove') {
      const entry = this.state.tracked[task.series_id];
      if (!entry) throw new EmbyError(404, '该剧不在 Emby 媒体库中');
      let deleted = false;
      if (task.delete_files) {
        const dir = this._seriesDir(entry);
        const rel = path.relative(this.libraryDir, dir);
        if (rel && !rel.startsWith('..') && !path.isAbsolute(rel) && fs.existsSync(dir)) {
          fs.rmSync(dir, { recursive: true, force: true });
          deleted = true;
        }
      }
      delete this.state.tracked[task.series_id];
      this._save();
      return { changed: deleted, message: `已移除：${entry.title}${deleted ? '（已删除库文件）' : '（保留库文件）'}` };
    }
    throw new EmbyError(400, '未知任务类型：' + type);
  }

  async _notifyEmby() {
    if (!this.embyUrl || !this.embyApiKey) return;
    const out = { at: nowIso(), ok: false, status: 0, error: '' };
    try {
      const resp = await fetch(this.embyUrl + '/Library/Refresh', {
        method: 'POST',
        headers: { 'X-Emby-Token': this.embyApiKey },
        signal: AbortSignal.timeout(15000),
      });
      out.status = resp.status;
      out.ok = resp.ok;
      if (!resp.ok) { out.error = 'HTTP ' + resp.status; Log.warn('通知 Emby 刷新失败 HTTP ' + resp.status); }
      else Log.info('已通知 Emby 刷新媒体库');
    } catch (e) {
      out.error = String(e && e.message ? e.message : e);
      Log.warn('通知 Emby 刷新失败: ' + out.error);
    }
    this.state.last_emby_notify = out;
    this._save();
  }

  // ==================== 对外操作 ====================

  /** 正在排队/运行的「整剧入库」任务是否包含某季。 */
  _activeAddShowFor(sid) {
    const s = String(sid || '');
    if (!s) return null;
    return this.state.tasks.find((t) => (t.status === 'queued' || t.status === 'running')
      && t.type === 'add_show'
      && (t.series_id === s || (Array.isArray(t.series_ids) && t.series_ids.includes(s)))) || null;
  }

  /**
   * 整剧入库（默认加入同剧所有季，跳过已入库的季）。
   * 只负责入队，上游的季解析与逐季入库全部在单并发 worker 里异步执行，
   * 播放页点「加入 Emby」/ 首页批量添加都会瞬间返回，不再有「读取季」卡顿。
   */
  enqueueAddShow(seriesIds, opts) {
    const o = opts || {};
    let ids = (Array.isArray(seriesIds) ? seriesIds : [seriesIds])
      .map((x) => String(x === undefined || x === null ? '' : x).trim()).filter(Boolean);
    ids = [...new Set(ids)];
    if (ids.length === 0) throw new EmbyError(400, '缺少 series_id');
    if (ids.length > 60) throw new EmbyError(400, '一次最多批量入库 60 部');
    for (const id of ids) {
      if (!/^\d{1,30}$/.test(id)) throw new EmbyError(400, 'series_id 必须是数字');
    }
    if (!this.envStreamBase && o.baseUrl) this._pickStreamBase(o.baseUrl);
    const skippedIds = ids.filter((id) => !!this.state.tracked[id]);
    const roots = ids.filter((id) => !this.state.tracked[id]);
    if (roots.length === 0) {
      return { ok: true, skipped: true, skipped_ids: skippedIds, task: null, message: '所选的剧都已加入 Emby，已跳过' };
    }
    // 已有整剧入库任务包含全部所选剧时直接复用，避免重复排队
    const active = this.state.tasks.find((t) => (t.status === 'queued' || t.status === 'running')
      && t.type === 'add_show'
      && Array.isArray(t.series_ids) && roots.every((r) => t.series_ids.includes(r) || t.series_id === r));
    if (active) {
      return { ok: true, skipped_ids: skippedIds, task: active, queued: true };
    }
    const srcTitles = (o.titles && typeof o.titles === 'object' && !Array.isArray(o.titles)) ? o.titles : {};
    const seriesTitles = {};
    for (const id of roots) {
      const t = srcTitles[id] !== undefined && srcTitles[id] !== null ? String(srcTitles[id]).trim() : '';
      seriesTitles[id] = t || (roots.length === 1 && o.title ? String(o.title).trim() : '');
    }
    const task = this._newTask('add_show', {
      series_id: roots[0],
      series_ids: roots,
      series_titles: seriesTitles,
      title: roots.length === 1 ? (o.title || '') : '',
      created_by: o.createdBy || '',
    });
    return { ok: true, skipped_ids: skippedIds, task };
  }

  enqueueAdd(sid, opts) {
    const id = String(sid || '').trim();
    if (!/^\d{1,30}$/.test(id)) throw new EmbyError(400, 'series_id 必须是数字');
    const o = opts || {};
    if (!this.envStreamBase && o.baseUrl) this._pickStreamBase(o.baseUrl);
    const existing = this.state.tracked[id];
    if (existing) {
      const active = this._activeTask('sync', id) || this._activeTask('add', id) || this._activeAddShowFor(id);
      return { ok: true, already: true, tracked: this._publicEntry(existing), task: active };
    }
    const active = this._activeTask('add', id) || this._activeAddShowFor(id);
    if (active) return { ok: true, already: false, task: active };
    const task = this._newTask('add', { series_id: id, created_by: o.createdBy || '' });
    return { ok: true, already: false, task };
  }

  enqueueSync(sid, opts) {
    const id = String(sid || '').trim();
    const entry = this.state.tracked[id];
    if (!entry) throw new EmbyError(404, '该剧还未加入 Emby 媒体库');
    const o = opts || {};
    if (!this.envStreamBase && o.baseUrl) this._pickStreamBase(o.baseUrl);
    const active = this._activeTask('sync', id) || this._activeTask('add', id) || this._activeAddShowFor(id);
    if (active) return { ok: true, task: active, queued: true };
    const task = this._newTask('sync', { series_id: id, title: entry.title, force: true, created_by: o.createdBy || '' });
    return { ok: true, task };
  }

  enqueueSyncAll(force, opts) {
    const o = opts || {};
    if (!this.envStreamBase && o.baseUrl) this._pickStreamBase(o.baseUrl);
    const active = this._activeTask('sync_all');
    if (active) return { ok: true, task: active, queued: true };
    const task = this._newTask('sync_all', { force: force !== false, periodic: o.periodic === true, created_by: o.createdBy || '' });
    return { ok: true, task };
  }

  enqueueRemove(sid, deleteFiles, opts) {
    const id = String(sid || '').trim();
    const entry = this.state.tracked[id];
    if (!entry) throw new EmbyError(404, '该剧还未加入 Emby 媒体库');
    const active = this._activeTask('remove', id);
    if (active) return { ok: true, task: active, queued: true };
    const o = opts || {};
    const task = this._newTask('remove', {
      series_id: id, title: entry.title, delete_files: deleteFiles === true, created_by: o.createdBy || '',
    });
    return { ok: true, task };
  }

  retryTask(taskId, opts) {
    const old = this.findTask(taskId);
    if (!old) throw new EmbyError(404, '任务不存在');
    if (old.status !== 'failed') throw new EmbyError(400, '只有失败的任务可以重试');
    const o = opts || {};
    if (old.type === 'add_show') {
      const roots = Array.isArray(old.series_ids) && old.series_ids.length ? old.series_ids : [old.series_id];
      return this.enqueueAddShow(roots, Object.assign({}, o, { titles: old.series_titles || {} }));
    }
    if (old.type === 'add') return this.enqueueAdd(old.series_id, o);
    if (old.type === 'sync') return this.enqueueSync(old.series_id, o);
    if (old.type === 'sync_all') return this.enqueueSyncAll(old.force !== false, o);
    if (old.type === 'remove') return this.enqueueRemove(old.series_id, old.delete_files, o);
    throw new EmbyError(400, '该任务不支持重试');
  }

  status(seriesId) {
    const sid = seriesId ? String(seriesId) : '';
    const out = {
      library_dir: this.libraryDir,
      quality: this.quality,
      stream_base_url: this.effectiveStreamBase(),
      emby_notify_enabled: !!(this.embyUrl && this.embyApiKey),
      sync_interval_min: this.syncIntervalMin,
      tracked: Object.values(this.state.tracked)
        .map((e) => this._publicEntry(e))
        .sort((a, b) => String(b.added_at).localeCompare(String(a.added_at))),
      tasks: this.state.tasks.slice(0, 40),
      recent_play_errors: this.state.recent_play_errors.slice(0, 30),
      last_sync_at: this.state.last_sync_at || '',
      last_emby_notify: this.state.last_emby_notify || null,
      current_task_id: this._currentId || '',
      queue_ids: this._queue.slice(),
      queued_count: this._queue.length,
    };
    if (sid) {
      const entry = this.state.tracked[sid] || null;
      const related = this.state.tasks.filter((t) => {
        if (!(t.type === 'add' || t.type === 'sync' || t.type === 'add_show')) return false;
        if (t.series_id === sid) return true;
        return Array.isArray(t.series_ids) && t.series_ids.includes(sid);
      });
      out.series = {
        series_id: sid,
        tracked: !!entry,
        entry: entry ? this._publicEntry(entry) : null,
        active_task: related.find((t) => t.status === 'queued' || t.status === 'running') || null,
        last_task: related[0] || null,
      };
    }
    return out;
  }

  // ==================== 定时同步 / 旧数据迁移 ====================

  /** 旧状态（每季独立目录 / 1.6.0 初版分组）→ 重新校验分组并整理媒体库（只触发一次）。 */
  scheduleMigrationIfNeeded() {
    if (!this._needsMigration) return;
    this._needsMigration = false;
    this.state.schema_version = 3;
    this._save();
    if (Object.keys(this.state.tracked).length === 0) return;
    Log.info('检测到旧版 Emby 入库记录：5 秒后自动重新校验制作方/季分组并整理媒体库…');
    const timer = setTimeout(() => {
      try {
        if (!this._activeTask('sync_all')) this.enqueueSyncAll(true, { createdBy: 'migrate' });
      } catch (e) {
        Log.warn('自动整理旧入库记录入队失败: ' + (e && e.message ? e.message : e));
      }
    }, 5000);
    if (timer.unref) timer.unref();
  }

  startPeriodic() {
    if (this._timer) return;
    if (!this.syncIntervalMin || this.syncIntervalMin <= 0) {
      Log.info('Emby 定时同步已关闭（EMBY_SYNC_INTERVAL_MIN=0）');
      return;
    }
    Log.info(`Emby 定时同步间隔：${this.syncIntervalMin} 分钟（只检查已入库且未完结的剧）`);
    this._timer = setInterval(() => {
      if (Object.keys(this.state.tracked).length === 0) return;
      if (this._activeTask('sync_all')) return;
      try {
        this.enqueueSyncAll(false, { periodic: true, createdBy: 'timer' });
      } catch (e) {
        Log.warn('Emby 定时同步入队失败: ' + (e && e.message ? e.message : e));
      }
    }, this.syncIntervalMin * 60 * 1000);
    if (this._timer.unref) this._timer.unref();
  }
}

module.exports = { EmbyService, EmbyError };

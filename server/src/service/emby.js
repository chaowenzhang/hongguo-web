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
      token: '',
      tracked: {},
      tasks: [],
      recent_play_errors: [],
      stream_base_url: '',
      last_sync_at: '',
      last_emby_notify: null,
    };
    this._queue = [];
    this._running = false;
    this._currentId = '';
    this._timer = null;
    this._load();
  }

  // ==================== 持久化 ====================

  _load() {
    try {
      if (fs.existsSync(STATE_FILE)) {
        const raw = JSON.parse(fs.readFileSync(STATE_FILE, 'utf8'));
        if (raw && typeof raw === 'object') Object.assign(this.state, raw);
      }
    } catch (e) {
      Log.warn('读取 Emby 状态失败，使用空状态: ' + (e && e.message ? e.message : e));
    }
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
    };
  }

  _newEntry(sid, meta, addedBy) {
    const title = String((meta && meta.title) || sid);
    return {
      series_id: String(sid),
      title,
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
      title: f.title || '',
      status: 'queued',
      message: '排队中',
      error: '',
      progress: { total: 0, done: 0, written: 0 },
      force: f.force === true,
      delete_files: f.delete_files === true,
      periodic: f.periodic === true,
      created_by: f.created_by || '',
      created_at: nowIso(),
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
    task.title = entry.title || task.title;
    const onProgress = (p) => {
      task.progress = { total: p.total, done: p.done, written: p.written };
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
    task.progress.total = entry.episode_count;
    task.progress.done = entry.episode_count;
    return writes;
  }

  async _runTask(task) {
    const baseUrl = '';
    const type = task.type;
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

  enqueueAdd(sid, opts) {
    const id = String(sid || '').trim();
    if (!/^\d{1,30}$/.test(id)) throw new EmbyError(400, 'series_id 必须是数字');
    const o = opts || {};
    if (!this.envStreamBase && o.baseUrl) this._pickStreamBase(o.baseUrl);
    const existing = this.state.tracked[id];
    if (existing) {
      const active = this._activeTask('sync', id) || this._activeTask('add', id);
      return { ok: true, already: true, tracked: this._publicEntry(existing), task: active };
    }
    const active = this._activeTask('add', id);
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
    const active = this._activeTask('sync', id) || this._activeTask('add', id);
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
      queued_count: this._queue.length,
    };
    if (sid) {
      const entry = this.state.tracked[sid] || null;
      const related = this.state.tasks.filter((t) => t.series_id === sid && (t.type === 'add' || t.type === 'sync'));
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

  // ==================== 定时同步 ====================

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

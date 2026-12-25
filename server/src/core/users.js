'use strict';
/**
 * 本地账号与会话存储。
 *
 * 沿用项目零依赖 + JSON 文件的风格：
 *   - server/config/users.json    账号（scrypt 加盐哈希，不存明文）
 *   - server/config/sessions.json 会话（只存 token 的 sha256，不存明文 token）
 *
 * 角色只有两种：admin（全部权限）、user（普通用户，可观看/下载，不能入库 Emby）。
 * 首次启动若不存在任何账号，会写入默认管理员 admin/admin，
 * 并带 must_reset=1，要求首次登录后强制修改账号名和密码。
 */

const crypto = require('crypto');
const fs = require('fs');
const path = require('path');
const Json = require('../util/json');
const Log = require('../util/log');

const USERS_FILE = path.join('server', 'config', 'users.json');
const SESSIONS_FILE = path.join('server', 'config', 'sessions.json');

const SCRYPT_N = 16384;
const SCRYPT_R = 8;
const SCRYPT_P = 1;
const KEYLEN = 64;

const ROLES = ['admin', 'user'];
const USERNAME_RE = /^[^\s/\\\x00-\x1f\x7f]{2,32}$/;

class AuthError extends Error {
  constructor(status, detail, code) {
    super(detail);
    this.name = 'AuthError';
    this.status = status;
    this.code = code || '';
  }
}

function hashPassword(pw) {
  const salt = crypto.randomBytes(16);
  const hash = crypto.scryptSync(String(pw), salt, KEYLEN, {
    N: SCRYPT_N, r: SCRYPT_R, p: SCRYPT_P, maxmem: 64 * 1024 * 1024,
  });
  return 'scrypt$' + SCRYPT_N + '$' + SCRYPT_R + '$' + SCRYPT_P + '$'
    + salt.toString('hex') + '$' + hash.toString('hex');
}

function verifyPassword(pw, stored) {
  try {
    const parts = String(stored || '').split('$');
    if (parts.length !== 6 || parts[0] !== 'scrypt') return false;
    const N = Number.parseInt(parts[1], 10);
    const r = Number.parseInt(parts[2], 10);
    const p = Number.parseInt(parts[3], 10);
    if (![N, r, p].every(Number.isFinite) || N <= 0 || r <= 0 || p <= 0) return false;
    const salt = Buffer.from(parts[4], 'hex');
    const expected = Buffer.from(parts[5], 'hex');
    const actual = crypto.scryptSync(String(pw), salt, expected.length, {
      N, r, p, maxmem: 128 * 1024 * 1024,
    });
    return actual.length === expected.length && crypto.timingSafeEqual(actual, expected);
  } catch (e) {
    return false;
  }
}

function nowIso() { return new Date().toISOString(); }

function writeFileAtomic(file, text) {
  const dir = path.dirname(file);
  fs.mkdirSync(dir, { recursive: true });
  const tmp = file + '.tmp-' + process.pid + '-' + crypto.randomBytes(4).toString('hex');
  fs.writeFileSync(tmp, text, { mode: 0o600 });
  fs.renameSync(tmp, file);
  try { fs.chmodSync(file, 0o600); } catch (e) { /* ignore */ }
}

function validateUsername(u) {
  const s = String(u === null || u === undefined ? '' : u).trim();
  if (!USERNAME_RE.test(s)) {
    throw new AuthError(400, '用户名需为 2-32 个字符，且不能包含空白、斜杠或控制字符');
  }
  return s;
}

function validatePassword(p, label) {
  const s = String(p === null || p === undefined ? '' : p);
  if (s.length < 6) throw new AuthError(400, (label || '密码') + '至少 6 位');
  if (s.length > 128) throw new AuthError(400, (label || '密码') + '不能超过 128 位');
  return s;
}

function validateRole(r) {
  const s = String(r === null || r === undefined ? '' : r).trim();
  if (ROLES.indexOf(s) < 0) throw new AuthError(400, '角色只能是 admin 或 user');
  return s;
}

// ==================== 账号存储 ====================

class UserStore {
  constructor(file) {
    this.file = file || USERS_FILE;
    this.users = [];
    this.load();
    if (this.users.length === 0) this._seedDefaultAdmin();
  }

  load() {
    this.users = [];
    try {
      if (!fs.existsSync(this.file)) return;
      const raw = JSON.parse(fs.readFileSync(this.file, 'utf8'));
      const arr = raw && Array.isArray(raw.users) ? raw.users : [];
      for (const u of arr) {
        if (!u || typeof u !== 'object') continue;
        if (!u.id || !u.username || !u.password_hash) continue;
        this.users.push({
          id: String(u.id),
          username: String(u.username),
          password_hash: String(u.password_hash),
          role: ROLES.indexOf(u.role) >= 0 ? u.role : 'user',
          enabled: u.enabled !== false,
          must_reset: u.must_reset === true,
          created_at: u.created_at || nowIso(),
          updated_at: u.updated_at || nowIso(),
          last_login_at: u.last_login_at || '',
        });
      }
    } catch (e) {
      Log.warn('读取账号文件失败，按空账号处理: ' + (e && e.message ? e.message : e));
      this.users = [];
    }
  }

  save() {
    try {
      writeFileAtomic(this.file, Json.stringifyPretty({ version: 1, users: this.users }));
    } catch (e) {
      Log.warn('写入账号文件失败: ' + (e && e.message ? e.message : e));
    }
  }

  _seedDefaultAdmin() {
    const now = nowIso();
    this.users.push({
      id: crypto.randomBytes(6).toString('hex'),
      username: 'admin',
      password_hash: hashPassword('admin'),
      role: 'admin',
      enabled: true,
      must_reset: true,
      created_at: now,
      updated_at: now,
      last_login_at: '',
    });
    this.save();
    Log.info('已创建默认管理员 admin/admin；首次登录会强制重新设置账号和密码');
  }

  _public(u) {
    return {
      id: u.id,
      username: u.username,
      role: u.role,
      enabled: u.enabled,
      must_reset: u.must_reset,
      created_at: u.created_at,
      updated_at: u.updated_at,
      last_login_at: u.last_login_at,
    };
  }

  findByUsername(username) {
    const key = String(username || '').trim().toLowerCase();
    if (!key) return null;
    return this.users.find((u) => u.username.toLowerCase() === key) || null;
  }

  findById(id) {
    return this.users.find((u) => u.id === String(id)) || null;
  }

  list(q) {
    const key = String(q || '').trim().toLowerCase();
    const out = this.users
      .filter((u) => !key || u.username.toLowerCase().includes(key))
      .map((u) => this._public(u));
    out.sort((a, b) => String(a.created_at).localeCompare(String(b.created_at)));
    return out;
  }

  countEnabledAdmins(exceptId) {
    return this.users.filter((u) => u.role === 'admin' && u.enabled && u.id !== exceptId).length;
  }

  authenticate(username, password) {
    const u = this.findByUsername(username);
    if (!u || !u.enabled) return null;
    if (!verifyPassword(password, u.password_hash)) return null;
    u.last_login_at = nowIso();
    this.save();
    return u;
  }

  create(payload) {
    const username = validateUsername(payload.username);
    const password = validatePassword(payload.password);
    const role = validateRole(payload.role || 'user');
    if (this.findByUsername(username)) throw new AuthError(409, '用户名已存在');
    const now = nowIso();
    const u = {
      id: crypto.randomBytes(6).toString('hex'),
      username,
      password_hash: hashPassword(password),
      role,
      enabled: payload.enabled !== false,
      must_reset: false,
      created_at: now,
      updated_at: now,
      last_login_at: '',
    };
    this.users.push(u);
    this.save();
    return this._public(u);
  }

  update(id, patch, opts) {
    const u = this.findById(id);
    if (!u) throw new AuthError(404, '账号不存在');
    const o = opts || {};
    const next = { ...u };
    if (patch.role !== undefined) next.role = validateRole(patch.role);
    if (patch.enabled !== undefined) next.enabled = patch.enabled !== false;
    if (patch.password !== undefined && patch.password !== null && patch.password !== '') {
      next.password_hash = hashPassword(validatePassword(patch.password, '新密码'));
    }
    if (patch.username !== undefined) next.username = validateUsername(patch.username);
    if (patch.username !== undefined && next.username.toLowerCase() !== u.username.toLowerCase()) {
      const other = this.findByUsername(next.username);
      if (other && other.id !== u.id) throw new AuthError(409, '用户名已存在');
    }
    // 保护：不能把最后一个启用的管理员降级或禁用
    if (u.role === 'admin' && u.enabled && (next.role !== 'admin' || next.enabled === false)) {
      if (this.countEnabledAdmins(u.id) < 1) {
        throw new AuthError(400, '至少需要保留一个启用的管理员账号');
      }
    }
    if (o.actorId && o.actorId === u.id && next.enabled === false) {
      throw new AuthError(400, '不能禁用当前登录的账号');
    }
    next.updated_at = nowIso();
    const idx = this.users.indexOf(u);
    this.users[idx] = next;
    this.save();
    return this._public(next);
  }

  delete(id, opts) {
    const u = this.findById(id);
    if (!u) throw new AuthError(404, '账号不存在');
    const o = opts || {};
    if (o.actorId && o.actorId === u.id) throw new AuthError(400, '不能删除当前登录的账号');
    if (u.role === 'admin' && u.enabled && this.countEnabledAdmins(u.id) < 1) {
      throw new AuthError(400, '至少需要保留一个启用的管理员账号');
    }
    this.users = this.users.filter((x) => x.id !== u.id);
    this.save();
    return { removed: true, id: u.id, username: u.username };
  }

  /** 首次登录后的强制改密：必须换新用户名与新密码。 */
  changeCredentials(id, newUsername, newPassword) {
    const u = this.findById(id);
    if (!u) throw new AuthError(404, '账号不存在');
    const username = validateUsername(newUsername);
    const password = validatePassword(newPassword, '新密码');
    if (username.toLowerCase() === u.username.toLowerCase()) {
      throw new AuthError(400, '请设置一个新的用户名（不能沿用原用户名）');
    }
    if (verifyPassword(password, u.password_hash)) {
      throw new AuthError(400, '请设置一个不同于原密码的新密码');
    }
    const other = this.findByUsername(username);
    if (other && other.id !== u.id) throw new AuthError(409, '用户名已存在');
    u.username = username;
    u.password_hash = hashPassword(password);
    u.must_reset = false;
    u.updated_at = nowIso();
    this.save();
    return this._public(u);
  }

  setPassword(id, newPassword) {
    const u = this.findById(id);
    if (!u) throw new AuthError(404, '账号不存在');
    u.password_hash = hashPassword(validatePassword(newPassword, '新密码'));
    u.updated_at = nowIso();
    this.save();
    return this._public(u);
  }
}

// ==================== 会话存储 ====================

function sha256hex(s) {
  return crypto.createHash('sha256').update(String(s)).digest('hex');
}

class SessionStore {
  constructor(file) {
    this.file = file || SESSIONS_FILE;
    this.ttlMs = (() => {
      const d = parseFloat(process.env.SESSION_TTL_DAYS || '7');
      return (Number.isFinite(d) && d > 0 ? d : 7) * 24 * 3600 * 1000;
    })();
    this.sessions = new Map(); // sha256(token) -> {user_id, created_at, expires_at}
    this.load();
  }

  load() {
    this.sessions = new Map();
    try {
      if (!fs.existsSync(this.file)) return;
      const raw = JSON.parse(fs.readFileSync(this.file, 'utf8'));
      const map = raw && raw.sessions && typeof raw.sessions === 'object' ? raw.sessions : {};
      const now = Date.now();
      for (const [k, v] of Object.entries(map)) {
        if (!v || !v.user_id || !v.expires_at) continue;
        if (Number(v.expires_at) <= now) continue;
        this.sessions.set(k, {
          user_id: String(v.user_id),
          created_at: Number(v.created_at) || now,
          expires_at: Number(v.expires_at),
        });
      }
    } catch (e) {
      Log.warn('读取会话文件失败，按空会话处理: ' + (e && e.message ? e.message : e));
      this.sessions = new Map();
    }
  }

  save() {
    try {
      const obj = {};
      for (const [k, v] of this.sessions.entries()) obj[k] = v;
      writeFileAtomic(this.file, Json.stringifyPretty({ version: 1, sessions: obj }));
    } catch (e) {
      Log.warn('写入会话文件失败: ' + (e && e.message ? e.message : e));
    }
  }

  create(userId) {
    const token = crypto.randomBytes(32).toString('hex');
    const now = Date.now();
    this.sessions.set(sha256hex(token), {
      user_id: String(userId),
      created_at: now,
      expires_at: now + this.ttlMs,
    });
    this.save();
    return { token, expires_at: Math.floor((now + this.ttlMs) / 1000), ttl_ms: this.ttlMs };
  }

  validate(token) {
    if (!token) return null;
    const key = sha256hex(token);
    const s = this.sessions.get(key);
    if (!s) return null;
    if (s.expires_at <= Date.now()) {
      this.sessions.delete(key);
      this.save();
      return null;
    }
    return { ...s, token_hash: key };
  }

  revoke(token) {
    if (!token) return false;
    const key = sha256hex(token);
    const hit = this.sessions.delete(key);
    if (hit) this.save();
    return hit;
  }

  revokeUser(userId, keepTokenHash) {
    let n = 0;
    for (const [k, v] of this.sessions.entries()) {
      if (v.user_id === String(userId) && k !== keepTokenHash) {
        this.sessions.delete(k);
        n++;
      }
    }
    if (n > 0) this.save();
    return n;
  }

  cleanup() {
    const now = Date.now();
    let n = 0;
    for (const [k, v] of this.sessions.entries()) {
      if (v.expires_at <= now) { this.sessions.delete(k); n++; }
    }
    if (n > 0) this.save();
    return n;
  }
}

module.exports = {
  AuthError,
  ROLES,
  UserStore,
  SessionStore,
  hashPassword,
  verifyPassword,
  validateUsername,
  validatePassword,
  validateRole,
};

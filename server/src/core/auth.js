'use strict';
/**
 * HTTP 鉴权辅助：Cookie / Bearer 令牌读取、会话 Cookie 写入、登录限流、请求来源判断。
 */

const COOKIE_NAME = 'hg_session';

function parseCookies(header) {
  const out = {};
  const raw = String(header || '');
  if (!raw) return out;
  for (const part of raw.split(';')) {
    const i = part.indexOf('=');
    if (i < 0) continue;
    const k = part.slice(0, i).trim();
    const v = part.slice(i + 1).trim();
    if (!k) continue;
    try { out[k] = decodeURIComponent(v); } catch (e) { out[k] = v; }
  }
  return out;
}

function bearerFromReq(req) {
  const h = req && req.headers ? req.headers.authorization : '';
  const m = /^Bearer\s+(.+)$/i.exec(String(h || '').trim());
  return m ? m[1].trim() : '';
}

/** 取请求里的会话令牌：优先 Authorization: Bearer，其次 Cookie hg_session。 */
function tokenFromReq(req) {
  const b = bearerFromReq(req);
  if (b) return b;
  const c = parseCookies(req && req.headers ? req.headers.cookie : '');
  return c[COOKIE_NAME] || '';
}

function isHttpsReq(req) {
  const xf = String((req.headers && req.headers['x-forwarded-proto']) || '').split(',')[0].trim().toLowerCase();
  if (xf === 'https') return true;
  return !!(req.socket && req.socket.encrypted);
}

function cookieSecure(req) {
  const env = String(process.env.COOKIE_SECURE || 'auto').trim().toLowerCase();
  if (env === '1' || env === 'true' || env === 'yes') return true;
  if (env === '0' || env === 'false' || env === 'no') return false;
  return isHttpsReq(req);
}

function buildSessionCookie(token, maxAgeSec, req) {
  const parts = [
    COOKIE_NAME + '=' + encodeURIComponent(token),
    'Path=/',
    'HttpOnly',
    'SameSite=Lax',
    'Max-Age=' + Math.max(0, Math.floor(Number(maxAgeSec) || 0)),
  ];
  if (cookieSecure(req)) parts.push('Secure');
  return parts.join('; ');
}

function clearSessionCookie(req) {
  return buildSessionCookie('', 0, req);
}

function clientIp(req) {
  const xff = String((req.headers && req.headers['x-forwarded-for']) || '').split(',')[0].trim();
  if (xff) return xff;
  return (req.socket && req.socket.remoteAddress) || 'unknown';
}

/**
 * 登录/校验限流：同一 IP+用户名 在窗口内失败次数超过上限即临时锁定。
 * 仅内存计数，重启清零，足够防在线暴力尝试。
 */
class LoginLimiter {
  constructor(maxFails, windowMs) {
    this.maxFails = maxFails || 8;
    this.windowMs = windowMs || 10 * 60 * 1000;
    this.map = new Map();
  }

  _prune(key, now) {
    const arr = (this.map.get(key) || []).filter((t) => now - t < this.windowMs);
    if (arr.length > 0) this.map.set(key, arr);
    else this.map.delete(key);
    return arr;
  }

  check(key) {
    const now = Date.now();
    const arr = this._prune(key, now);
    if (arr.length < this.maxFails) return { blocked: false, retryAfterSec: 0 };
    const waitMs = this.windowMs - (now - arr[0]);
    return { blocked: true, retryAfterSec: Math.max(1, Math.ceil(waitMs / 1000)) };
  }

  fail(key) {
    const now = Date.now();
    const arr = this._prune(key, now);
    arr.push(now);
    this.map.set(key, arr);
  }

  reset(key) { this.map.delete(key); }
}

/**
 * 从请求解析当前登录用户。
 * @returns {{user: object, token: string, session: object}|null}
 */
function authenticate(req, users, sessions) {
  const token = tokenFromReq(req);
  if (!token) return null;
  const session = sessions.validate(token);
  if (!session) return null;
  const user = users.findById(session.user_id);
  if (!user || !user.enabled) return null;
  return { user, token, session };
}

module.exports = {
  COOKIE_NAME,
  parseCookies,
  bearerFromReq,
  tokenFromReq,
  isHttpsReq,
  cookieSecure,
  buildSessionCookie,
  clearSessionCookie,
  clientIp,
  LoginLimiter,
  authenticate,
};

'use strict';
/**
 * Emby 媒体库文件生成：tvshow.nfo / poster.* / Season 01/*.strm + *.nfo。
 * 逻辑与 hongguo-emby-bridge 中已验证的实现一致，改为在 web 进程内直接调用。
 */

const fs = require('fs');
const path = require('path');
const Log = require('../util/log');

function xmlEsc(s) {
  return String(s === null || s === undefined ? '' : s)
    .replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;').replace(/'/g, '&apos;');
}

function sanitizeName(s, maxLen) {
  const out = String(s === null || s === undefined ? '' : s)
    .replace(/[\\/:*?"<>|\x00-\x1f]/g, ' ')
    .replace(/\s+/g, ' ')
    .trim()
    .replace(/[. ]+$/g, '');
  return Array.from(out).slice(0, maxLen).join('').trim();
}

function fmtDate(epochSec) {
  const n = Number(epochSec);
  if (!Number.isFinite(n) || n <= 0) return '';
  const d = new Date(n * 1000);
  if (Number.isNaN(d.getTime())) return '';
  const p = (x) => String(x).padStart(2, '0');
  return `${d.getFullYear()}-${p(d.getMonth() + 1)}-${p(d.getDate())}`;
}

function writeIfChanged(file, content) {
  try {
    if (fs.existsSync(file) && fs.readFileSync(file, 'utf8') === content) return 0;
  } catch (e) { /* ignore */ }
  fs.mkdirSync(path.dirname(file), { recursive: true });
  fs.writeFileSync(file, content);
  return 1;
}

function buildShowNfo(meta, groupKey, baseTitle) {
  const title = baseTitle || meta.title || groupKey;
  const L = [];
  L.push('<?xml version="1.0" encoding="utf-8" standalone="yes"?>');
  L.push('<tvshow>');
  L.push('  <title>' + xmlEsc(title) + '</title>');
  L.push('  <originaltitle>' + xmlEsc(title) + '</originaltitle>');
  if (meta.abstract) {
    L.push('  <plot>' + xmlEsc(meta.abstract) + '</plot>');
    L.push('  <outline>' + xmlEsc(meta.abstract) + '</outline>');
  }
  for (const g of (Array.isArray(meta.category) ? meta.category : [])) {
    if (g) L.push('  <genre>' + xmlEsc(g) + '</genre>');
  }
  for (const t of (Array.isArray(meta.tags) ? meta.tags : [])) {
    if (t) L.push('  <tag>' + xmlEsc(t) + '</tag>');
  }
  L.push('  <studio>红果短剧</studio>');
  const prem = fmtDate(meta.create_time);
  if (prem) L.push('  <premiered>' + prem + '</premiered>');
  L.push('  <status>' + (meta.status === '完结' ? 'Ended' : 'Continuing') + '</status>');
  L.push('  <lockdata>true</lockdata>');
  L.push('  <uniqueid type="hongguo-group" default="true">' + xmlEsc(groupKey || '') + '</uniqueid>');
  L.push('</tvshow>');
  return L.join('\n') + '\n';
}

function buildEpisodeNfo(ep, seasonNum, num) {
  const title = ep.title ? String(ep.title) : ('第' + num + '集');
  const L = [];
  L.push('<?xml version="1.0" encoding="utf-8" standalone="yes"?>');
  L.push('<episodedetails>');
  L.push('  <title>' + xmlEsc(title) + '</title>');
  L.push('  <season>' + seasonNum + '</season>');
  L.push('  <episode>' + num + '</episode>');
  if (ep.duration) L.push('  <runtime>' + Math.max(0, Math.round(Number(ep.duration) / 60)) + '</runtime>');
  L.push('  <lockdata>true</lockdata>');
  L.push('</episodedetails>');
  return L.join('\n') + '\n';
}

async function ensurePoster(seriesDir, meta) {
  if (!meta || !meta.cover) return 0;
  for (const ext of ['jpg', 'png', 'webp']) {
    const f = path.join(seriesDir, 'poster.' + ext);
    try {
      if (fs.existsSync(f) && fs.statSync(f).size > 1024) return 0;
    } catch (e) { /* ignore */ }
  }
  let buf;
  let ct = '';
  try {
    const resp = await fetch(String(meta.cover), {
      headers: { 'User-Agent': 'Mozilla/5.0 (compatible; hongguo-web-emby)' },
      signal: AbortSignal.timeout(30000),
    });
    if (!resp.ok) { Log.warn('下载 Emby 海报失败 HTTP ' + resp.status); return 0; }
    ct = String(resp.headers.get('content-type') || '').toLowerCase();
    buf = Buffer.from(await resp.arrayBuffer());
  } catch (e) {
    Log.warn('下载 Emby 海报失败: ' + (e && e.message ? e.message : e));
    return 0;
  }
  if (buf.length < 1024) return 0;
  let name = '';
  if (ct.includes('image/jpeg') || ct.includes('image/jpg')) name = 'poster.jpg';
  else if (ct.includes('image/png')) name = 'poster.png';
  else if (ct.includes('image/webp')) name = 'poster.webp';
  else return 0;
  try {
    fs.mkdirSync(seriesDir, { recursive: true });
    fs.writeFileSync(path.join(seriesDir, name), buf);
    return 1;
  } catch (e) {
    Log.warn('写入 Emby 海报失败: ' + (e && e.message ? e.message : e));
    return 0;
  }
}

/**
 * 把一部剧写入 Emby 媒体库目录。
 * @returns {Promise<number>} 写入/更新的文件数
 */
async function writeSeries(entry, detail, opts) {
  const o = opts || {};
  const libraryDir = o.libraryDir;
  const token = o.token;
  const baseUrl = String(o.streamBase || '').replace(/\/+$/, '');
  if (!libraryDir) throw new Error('未配置 Emby 媒体库目录');
  if (!baseUrl) throw new Error('未配置 EMBY_STREAM_BASE_URL（或无法从请求推导出 Emby 可访问的地址）');

  const meta = (detail && detail.meta) || {};
  const eps = Array.isArray(detail && detail.episodes) ? detail.episodes.slice() : [];
  const seasonNum = Math.max(1, Math.trunc(Number(entry.season) || 1));
  const baseTitle = entry.base_title || meta.title || entry.series_id;
  entry.title = meta.title || entry.title || entry.series_id;
  entry.original_title = meta.title || entry.original_title || entry.title;
  entry.status = meta.status || entry.status || '';
  entry.episode_count = eps.length || Number(meta.episode_cnt) || 0;
  entry.abstract = meta.abstract || '';
  entry.cover = meta.cover || '';
  entry.categories = Array.isArray(meta.category) ? meta.category : [];

  // 同一部剧（基础名 + 制作方）所有季共用一个剧目录；每季写进 Season 0N/
  const seriesDir = path.join(libraryDir, entry.folder);
  fs.mkdirSync(seriesDir, { recursive: true });
  let writes = 0;

  writes += writeIfChanged(path.join(seriesDir, 'tvshow.nfo'),
    buildShowNfo(meta, entry.group_id || entry.series_id, baseTitle));
  writes += await ensurePoster(seriesDir, meta);

  const seasonDir = path.join(seriesDir, 'Season ' + String(seasonNum).padStart(2, '0'));
  fs.mkdirSync(seasonDir, { recursive: true });

  const ordered = eps.map((e, i) => {
    const n = Number(e && e.index);
    return { ep: e || {}, num: Number.isFinite(n) && n > 0 ? Math.trunc(n) : (i + 1) };
  }).sort((a, b) => a.num - b.num);

  const total = ordered.length;
  let done = 0;
  for (const { ep, num } of ordered) {
    const vid = String(ep.vid || '');
    if (!/^\d{1,30}$/.test(vid)) { done++; continue; }
    const se = 'S' + String(seasonNum).padStart(2, '0') + 'E' + String(num).padStart(3, '0');
    const base = entry.file_base + ' - ' + se;
    writes += writeIfChanged(path.join(seasonDir, base + '.strm'),
      baseUrl + '/v/' + token + '/' + vid + '.mp4\n');
    writes += writeIfChanged(path.join(seasonDir, base + '.nfo'), buildEpisodeNfo(ep, seasonNum, num));
    done++;
    if (typeof o.onProgress === 'function') o.onProgress({ done, total, writes });
  }
  return writes;
}

module.exports = { writeSeries, sanitizeName, xmlEsc, fmtDate, writeIfChanged };

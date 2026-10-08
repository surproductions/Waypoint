'use strict';
/*
 * Sign-in for Waypoint. People join by proving they own an email at an allowed
 * airline domain (or an address the admin approved, for family and retirees):
 * we email a 6-digit code, and a correct code starts a session (an HttpOnly
 * cookie). The admin signs in with ADMIN_PASSWORD and can see, revoke, restore
 * and delete accounts, and edit the allowed domains and approved addresses.
 * Stored in Upstash when it is on, otherwise in memory.
 */
const crypto = require('crypto');
const store = require('./store');

const USERS_KEY = 'au:users';
const RULES_KEY = 'au:rules';
const SESSION_TTL = 180 * 86400;
const ADMIN_SESSION_TTL = 12 * 3600;
const CODE_TTL = 15 * 60;
const MAX_USERS = 3000;
const DEFAULT_DOMAINS = (process.env.ALLOWED_EMAIL_DOMAINS || 'delta.com')
  .split(',').map(d => d.trim().toLowerCase()).filter(Boolean);
const ADMIN_PASSWORD = (process.env.ADMIN_PASSWORD || '').trim();

class AuthError extends Error {
  constructor(message, status = 400) { super(message); this.status = status; }
}

const mem = new Map();
const locks = new Map();
const sha = v => crypto.createHash('sha256').update(String(v)).digest('hex');
const text = (v, max) => String(v ?? '').replace(/\s+/g, ' ').trim().slice(0, max);
const same = (a, b) => typeof a === 'string' && typeof b === 'string' && a.length === b.length
  && crypto.timingSafeEqual(Buffer.from(a), Buffer.from(b));

async function read(key, fallback) {
  if (mem.has(key)) return mem.get(key);
  const v = await store.get(key);
  if (v !== undefined) { mem.set(key, v); return v; }
  return fallback;
}
async function write(key, v, ttl) { mem.set(key, v); await store.set(key, v, ttl); }
async function del(key) { mem.delete(key); await store.del(key); }
function change(key, fallback, ttl, fn) {
  const prev = locks.get(key) || Promise.resolve();
  const next = prev.catch(() => {}).then(async () => {
    const v = await read(key, fallback());
    const out = await fn(v);
    await write(key, v, ttl);
    return out;
  });
  locks.set(key, next);
  next.finally(() => { if (locks.get(key) === next) locks.delete(key); }).catch(() => {});
  return next;
}
const KEEP = 10 * 365 * 86400;
const freshUsers = () => ({ users: {} });
const freshRules = () => ({ domains: DEFAULT_DOMAINS, emails: [] });

// Simple per-key rate limits kept in memory.
const hits = new Map();
function limit(key, max, windowMs, message) {
  const now = Date.now();
  const recent = (hits.get(key) || []).filter(t => now - t < windowMs);
  if (recent.length >= max) throw new AuthError(message, 429);
  hits.set(key, [...recent, now]);
}

/* ---------- who may join ---------- */
const cleanEmail = v => {
  const e = String(v || '').trim().toLowerCase();
  if (!/^[^\s@]+@[a-z0-9-]+(\.[a-z0-9-]+)+$/.test(e) || e.length > 120) throw new AuthError('Enter a valid email address.');
  return e;
};
async function rules() { return read(RULES_KEY, freshRules()); }
async function eligible(email) {
  const r = await rules();
  const domain = email.split('@')[1];
  return r.emails.includes(email) || r.domains.some(d => domain === d || domain.endsWith('.' + d));
}

/* ---------- email ---------- */
const MAIL_FROM = (process.env.MAIL_FROM || '').trim();
const RESEND = (process.env.RESEND_API_KEY || '').trim();
const BREVO = (process.env.BREVO_API_KEY || '').trim();
const mailReady = () => Boolean(MAIL_FROM && (RESEND || BREVO));

async function sendCode(email, code) {
  const subject = `Your Waypoint code: ${code}`;
  const body = `Your Waypoint sign-in code is ${code}. It works for 15 minutes.\n\nIf you didn't ask for this, you can ignore this email.`;
  let res;
  if (RESEND) {
    res = await fetch('https://api.resend.com/emails', {
      method: 'POST',
      headers: { Authorization: `Bearer ${RESEND}`, 'Content-Type': 'application/json' },
      body: JSON.stringify({ from: MAIL_FROM, to: [email], subject, text: body }),
      signal: AbortSignal.timeout(10000),
    });
  } else {
    const m = MAIL_FROM.match(/^(.*)<(.+)>$/);
    res = await fetch('https://api.brevo.com/v3/smtp/email', {
      method: 'POST',
      headers: { 'api-key': BREVO, 'Content-Type': 'application/json', accept: 'application/json' },
      body: JSON.stringify({
        sender: m ? { name: m[1].trim() || 'Waypoint', email: m[2].trim() } : { name: 'Waypoint', email: MAIL_FROM },
        to: [{ email }], subject, textContent: body,
      }),
      signal: AbortSignal.timeout(10000),
    });
  }
  if (!res.ok) {
    console.warn('Email send failed:', res.status, (await res.text().catch(() => '')).slice(0, 200));
    throw new AuthError("The code email couldn't be sent. Try again in a minute.", 502);
  }
}

/* ---------- sign in with an email code ---------- */
async function start(rawEmail, ip) {
  if (!mailReady()) throw new AuthError("Email sign-in isn't set up on the server yet. Ask the admin.", 503);
  const email = cleanEmail(rawEmail);
  limit('ip:' + ip, 20, 3600e3, 'Too many sign-in attempts. Try again in an hour.');
  limit('em:' + email, 5, 3600e3, 'Too many codes for this email. Try again in an hour.');
  const data = await read(USERS_KEY, freshUsers());
  const existing = Object.values(data.users).find(u => u.email === email);
  if (existing?.status === 'revoked') throw new AuthError('This account has been turned off. Contact the admin.', 403);
  if (!existing && !(await eligible(email))) {
    throw new AuthError('That email isn\'t from an eligible airline. Use your work email, or ask the admin to approve your address.', 403);
  }
  const code = String(crypto.randomInt(0, 1e6)).padStart(6, '0');
  await write('au:c:' + sha(email), { hash: sha(email + ':' + code), tries: 0, at: Date.now() }, CODE_TTL);
  await sendCode(email, code);
  return { sent: true, needsName: !existing };
}

async function verify(rawEmail, rawCode, rawName) {
  const email = cleanEmail(rawEmail);
  const code = String(rawCode || '').replace(/\D/g, '');
  const key = 'au:c:' + sha(email);
  const pending = await read(key, null);
  if (!pending) throw new AuthError('That code has expired. Ask for a new one.', 400);
  if (pending.tries >= 5) { await del(key); throw new AuthError('Too many wrong codes. Ask for a new one.', 429); }
  if (!same(pending.hash, sha(email + ':' + code))) {
    pending.tries++;
    await write(key, pending, CODE_TTL);
    throw new AuthError('That code isn\'t right. Check the email and try again.', 400);
  }
  await del(key);
  const name = text(rawName, 30);
  const user = await change(USERS_KEY, freshUsers, KEEP, async data => {
    let u = Object.values(data.users).find(x => x.email === email);
    if (u?.status === 'revoked') throw new AuthError('This account has been turned off. Contact the admin.', 403);
    if (!u) {
      if (!(await eligible(email))) throw new AuthError('That email isn\'t eligible any more. Ask the admin.', 403);
      if (!name) throw new AuthError('Enter your name.', 400);
      if (Object.keys(data.users).length >= MAX_USERS) throw new AuthError('Sign-ups are full right now.', 503);
      u = { id: crypto.randomBytes(6).toString('base64url'), email, name, status: 'active', created: Date.now(), sessions: [] };
      data.users[u.id] = u;
    }
    u.lastSeen = Date.now();
    return u;
  });
  return { token: await newSession(user.id, false), user: publicUser(user) };
}

/* ---------- sessions ---------- */
async function newSession(userId, admin) {
  const token = crypto.randomBytes(32).toString('base64url');
  const h = sha(token);
  const ttl = admin ? ADMIN_SESSION_TTL : SESSION_TTL;
  await write('au:s:' + h, { userId, admin, created: Date.now(), expires: Date.now() + ttl * 1000 }, ttl);
  await change(USERS_KEY, freshUsers, KEEP, data => {
    const u = data.users[userId];
    if (u) u.sessions = [...(u.sessions || []).slice(-9), h];
  });
  return token;
}

const publicUser = u => ({ id: u.id, email: u.email, name: u.name, admin: u.id === 'admin' });

// Returns { user, admin } or null. Looked-up sessions are remembered for a minute.
const sessionCache = new Map();
async function session(token) {
  if (!token || token.length > 100) return null;
  const h = sha(token);
  const hit = sessionCache.get(h);
  if (hit && Date.now() - hit.t < 60e3) return hit.v;
  const s = await read('au:s:' + h, null);
  let v = null;
  if (s && s.expires > Date.now()) {
    const data = await read(USERS_KEY, freshUsers());
    const u = data.users[s.userId];
    if (u && u.status === 'active') {
      v = { user: publicUser(u), admin: Boolean(s.admin) };
      if (!u.lastSeen || Date.now() - u.lastSeen > 3600e3) {
        change(USERS_KEY, freshUsers, KEEP, d => { if (d.users[u.id]) d.users[u.id].lastSeen = Date.now(); }).catch(() => {});
      }
    }
  }
  sessionCache.set(h, { t: Date.now(), v });
  return v;
}

async function endSession(token) {
  if (!token) return;
  const h = sha(token);
  sessionCache.delete(h);
  await del('au:s:' + h);
}

async function rename(userId, rawName) {
  const name = text(rawName, 30);
  if (!name) throw new AuthError('Enter your name.');
  await change(USERS_KEY, freshUsers, KEEP, data => { if (data.users[userId]) data.users[userId].name = name; });
  sessionCache.clear();
  return { name };
}

/* ---------- admin ---------- */
async function adminLogin(password, ip) {
  if (!ADMIN_PASSWORD) throw new AuthError('Set ADMIN_PASSWORD on the server to use admin sign-in.', 503);
  limit('admin:' + ip, 10, 3600e3, 'Too many tries. Try again in an hour.');
  if (!same(sha(String(password || '')), sha(ADMIN_PASSWORD))) throw new AuthError('Wrong admin password.', 403);
  await change(USERS_KEY, freshUsers, KEEP, data => {
    if (!data.users.admin) {
      data.users.admin = { id: 'admin', email: 'admin', name: 'Admin', status: 'active', created: Date.now(), sessions: [] };
    }
    data.users.admin.status = 'active';
    data.users.admin.lastSeen = Date.now();
  });
  const data = await read(USERS_KEY, freshUsers());
  return { token: await newSession('admin', true), user: publicUser(data.users.admin) };
}

async function listUsers() {
  const data = await read(USERS_KEY, freshUsers());
  return Object.values(data.users).filter(u => u.id !== 'admin')
    .sort((a, b) => (b.lastSeen || b.created) - (a.lastSeen || a.created))
    .map(u => ({ id: u.id, email: u.email, name: u.name, status: u.status, created: u.created, lastSeen: u.lastSeen || null }));
}

async function setStatus(id, status) {
  if (id === 'admin') throw new AuthError("The admin account can't be changed here.");
  const ended = await change(USERS_KEY, freshUsers, KEEP, data => {
    const u = data.users[id];
    if (!u) throw new AuthError('Account not found.', 404);
    u.status = status;
    const s = status === 'revoked' ? (u.sessions || []) : [];
    if (status === 'revoked') u.sessions = [];
    return s;
  });
  await Promise.all(ended.map(h => del('au:s:' + h)));
  sessionCache.clear();
  return { ok: true };
}

async function removeUser(id) {
  if (id === 'admin') throw new AuthError("The admin account can't be deleted.");
  const ended = await change(USERS_KEY, freshUsers, KEEP, data => {
    const u = data.users[id];
    if (!u) return [];
    delete data.users[id];
    return u.sessions || [];
  });
  await Promise.all(ended.map(h => del('au:s:' + h)));
  sessionCache.clear();
  return { ok: true };
}

async function getRules() { return rules(); }
async function setRules(body) {
  const domains = [...new Set((body.domains || []).map(d => String(d).trim().toLowerCase().replace(/^@/, ''))
    .filter(d => /^[a-z0-9-]+(\.[a-z0-9-]+)+$/.test(d)))].slice(0, 100);
  const emails = [...new Set((body.emails || []).map(e => String(e).trim().toLowerCase())
    .filter(e => /^[^\s@]+@[a-z0-9-]+(\.[a-z0-9-]+)+$/.test(e)))].slice(0, 500);
  const r = { domains, emails };
  await write(RULES_KEY, r, KEEP);
  return r;
}

module.exports = {
  AuthError, start, verify, session, endSession, rename,
  adminLogin, listUsers, setStatus, removeUser, getRules, setRules,
  status: () => ({ mail: mailReady(), admin: Boolean(ADMIN_PASSWORD), persistent: store.enabled }),
};

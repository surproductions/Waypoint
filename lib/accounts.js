'use strict';
/*
 * Sign-in for Waypoint, with email codes (no passwords). An account belongs to a
 * personal email (Gmail, iCloud...), so people keep it if they change jobs. New people
 * need a one-time invite code from the admin (au:inv) and verify their personal email;
 * addresses the admin approved don't need a code. Work-domain addresses can't start an
 * account. (Confirming a work email by code was dropped in Oct 2026 because airline mail
 * filters held the codes; workStart/workVerify remain for nothing but old links. Accounts
 * that confirmed one keep user.work { hash, domain }.) Older accounts that signed up with a work email keep
 * working and can switch to a personal email in Settings (the old address becomes their
 * confirmed work email). A correct code starts a session (an HttpOnly cookie). The admin signs in with ADMIN_PASSWORD and can see, revoke, restore
 * and delete accounts, and edit the allowed domains and approved addresses.
 * Limits the admin sets (au:limits): how many active accounts may exist and how many
 * devices may be signed in at once across everyone (the admin doesn't count). Each
 * account's sessions are listed on it as { h, exp } so they can be counted.
 * Stored in Upstash when it is on, otherwise in memory.
 */
const crypto = require('crypto');
const store = require('./store');
const webauthn = require('@simplewebauthn/server');

const USERS_KEY = 'au:users';
const RULES_KEY = 'au:rules';
const LIMITS_KEY = 'au:limits';
const DEFAULT_LIMITS = { maxUsers: Number(process.env.MAX_ACCOUNTS) || 100, maxSessions: Number(process.env.MAX_SESSIONS) || 200 };
const PER_PERSON = 10; // devices one account can have signed in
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
  const v = await store.need(key); // throws when it can't be read: never "no accounts"
  if (mem.has(key)) return mem.get(key);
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
async function isWorkEmail(email) {
  const r = await rules();
  const domain = email.split('@')[1];
  return r.domains.some(d => domain === d || domain.endsWith('.' + d));
}
const workHash = email => sha('work:' + email);

/* ---------- limits: active accounts and signed-in devices ---------- */
async function limits() { return { ...DEFAULT_LIMITS, ...(await read(LIMITS_KEY, {})) }; }
async function setLimits(body = {}) {
  const num = (v, name) => {
    const n = Math.round(Number(v));
    if (!Number.isFinite(n) || n < 1 || n > 100000) throw new AuthError(`Enter a number of ${name} (1 or more).`);
    return n;
  };
  const next = { ...(await read(LIMITS_KEY, {})) };
  if (body.maxUsers !== undefined) next.maxUsers = num(body.maxUsers, 'accounts');
  if (body.maxSessions !== undefined) next.maxSessions = num(body.maxSessions, 'devices');
  await write(LIMITS_KEY, next, KEEP);
  return usage();
}
const people = data => Object.values(data.users).filter(u => u.id !== 'admin');
const activeCount = data => people(data).filter(u => u.status === 'active').length;
// Live sessions of one account. Older entries were plain hashes: look those up once.
async function liveSessions(u) {
  const now = Date.now();
  const out = [];
  for (const e of u.sessions || []) {
    if (typeof e === 'string') {
      const s = await read('au:s:' + e, null);
      if (s && s.expires > now) out.push({ h: e, exp: s.expires });
    } else if (e && e.exp > now) out.push(e);
  }
  u.sessions = out;
  return out;
}
async function sessionCount(data) {
  let n = 0;
  for (const u of people(data)) n += (await liveSessions(u)).length;
  return n;
}
async function usage() {
  const lim = await limits();
  return change(USERS_KEY, freshUsers, KEEP, async data => ({
    ...lim, users: activeCount(data), sessions: await sessionCount(data),
  }));
}
const FULL_USERS = 'Waypoint is full right now: it has reached the most accounts the admin allows. Ask the admin to make room.';
const FULL_SESSIONS = 'Too many devices are signed in to Waypoint right now. Try again later, or ask the admin.';

/* ---------- email ---------- */
const MAIL_FROM = (process.env.MAIL_FROM || '').trim();
const RESEND = (process.env.RESEND_API_KEY || '').trim();
const BREVO = (process.env.BREVO_API_KEY || '').trim();
const mailReady = () => Boolean(MAIL_FROM && (RESEND || BREVO));

async function sendCode(email, code, kind = 'signin') {
  const subject = kind === 'work' ? `Confirm your work email for Waypoint: ${code}`
    : kind === 'change' ? `Confirm your new Waypoint email: ${code}` : `Your Waypoint code: ${code}`;
  const what = kind === 'work' ? `Your code to confirm this work email for Waypoint is ${code}. Waypoint only checks that you work for an airline; it won't email this address again.`
    : kind === 'change' ? `Your code to make this your Waypoint sign-in email is ${code}.` : `Your Waypoint sign-in code is ${code}.`;
  const body = `${what} It works for 15 minutes.\n\nIf you didn't ask for this, you can ignore this email.`;
  await sendMail(email, subject, body, "The code email couldn't be sent. Try again in a minute.");
}

// One plain-text email through Resend or Brevo (sign-in codes, and support replies to people who wrote in
// without signing in).
async function sendMail(email, subject, body, failMessage = "The email couldn't be sent. Try again in a minute.") {
  if (!mailReady()) throw new AuthError("Email isn't set up on the server yet.", 503);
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
    throw new AuthError(failMessage, 502);
  }
}

/* ---------- sign in with an email code ---------- */
const PERSONAL_FIRST = 'Please use a personal email (like Gmail, iCloud or Outlook) for your account, so you keep it if you change jobs.';

/* ---------- invite codes (new accounts) ----------
 * New people need a one-time invite code that only the admin can make (Settings → Invite codes).
 * Addresses on the admin's approved list don't need one. au:inv = { codes: { CODE: { note, created,
 * expires, usedBy, usedName, usedAt } } }. Codes are short so they're easy to text. */
const INV_KEY = 'au:inv';
const INV_TTL_DAYS = 30;
const INV_ALPHABET = 'ABCDEFGHJKMNPQRSTUVWXYZ23456789'; // no 0/O or 1/I/L
const freshInvites = () => ({ codes: {} });
const cleanInvite = v => String(v || '').toUpperCase().replace(/[^A-Z0-9]/g, '');
const showInvite = c => `${c.slice(0, 4)}-${c.slice(4)}`;
const INVITE_BAD = 'That invite code isn\'t right, has been used, or has expired. Ask the admin for a new one.';
async function inviteOk(raw) {
  const c = cleanInvite(raw);
  const inv = (await read(INV_KEY, freshInvites())).codes[c];
  return Boolean(inv && !inv.usedAt && inv.expires > Date.now());
}
async function createInvite(note) {
  return change(INV_KEY, freshInvites, KEEP, data => {
    const now = Date.now();
    // Tidy: drop expired unused codes and used ones older than 90 days.
    for (const [k, v] of Object.entries(data.codes)) if ((!v.usedAt && v.expires < now) || (v.usedAt && now - v.usedAt > 90 * 86400e3)) delete data.codes[k];
    if (Object.values(data.codes).filter(v => !v.usedAt).length >= 50) throw new AuthError('You have 50 unused invite codes. Delete some first.', 400);
    let c;
    do c = Array.from({ length: 8 }, () => INV_ALPHABET[crypto.randomInt(0, INV_ALPHABET.length)]).join(''); while (data.codes[c]);
    data.codes[c] = { note: text(note, 40), created: now, expires: now + INV_TTL_DAYS * 86400e3 };
    return listInvitesFrom(data);
  });
}
const listInvitesFrom = data => Object.entries(data.codes)
  .map(([c, v]) => ({ code: showInvite(c), note: v.note || '', created: v.created, expires: v.expires, usedAt: v.usedAt || null, usedName: v.usedName || null, expired: !v.usedAt && v.expires < Date.now() }))
  .sort((a, b) => b.created - a.created);
async function listInvites() { return listInvitesFrom(await read(INV_KEY, freshInvites())); }
async function deleteInvite(raw) {
  const c = cleanInvite(raw);
  return change(INV_KEY, freshInvites, KEEP, data => { delete data.codes[c]; return listInvitesFrom(data); });
}
// Mark a code used before the account is made (so two people can't share one); undo if that fails.
async function useInvite(raw, email, name) {
  const c = cleanInvite(raw);
  await change(INV_KEY, freshInvites, KEEP, data => {
    const inv = data.codes[c];
    if (!inv || inv.usedAt || inv.expires < Date.now()) throw new AuthError(INVITE_BAD, 403);
    Object.assign(inv, { usedAt: Date.now(), usedBy: sha(email), usedName: name });
  });
  return c;
}
// The app's join screen checks the code before it asks for an email (the same 10 tries an hour as start), and says
// at once when Waypoint is full. Nothing is used up here: verify still uses the code when the account is made.
async function checkInvite(rawInvite, ip) {
  if (!mailReady()) throw new AuthError("Email sign-in isn't set up on the server yet. Ask the admin.", 503);
  const c = cleanInvite(rawInvite);
  if (c.length !== 8) throw new AuthError('Invite codes have 8 letters and numbers, like ABCD-EFGH.', 400);
  limit('inv:' + ip, 10, 3600e3, 'Too many invite code tries. Try again in an hour.');
  if (!(await inviteOk(c))) throw new AuthError(INVITE_BAD, 403);
  if (activeCount(await read(USERS_KEY, freshUsers())) >= (await limits()).maxUsers) throw new AuthError(FULL_USERS, 403);
  return { ok: true, code: showInvite(c) };
}
async function releaseInvite(c) {
  await change(INV_KEY, freshInvites, KEEP, data => { const inv = data.codes[c]; if (inv) { delete inv.usedAt; delete inv.usedBy; delete inv.usedName; } }).catch(() => {});
}
// Codes: one pending code per purpose and address.
async function newCode(key, extra = {}) {
  const code = String(crypto.randomInt(0, 1e6)).padStart(6, '0');
  await write(key, { hash: sha(key + ':' + code), tries: 0, at: Date.now(), ...extra }, CODE_TTL);
  return code;
}
async function checkCode(key, rawCode) {
  const code = String(rawCode || '').replace(/\D/g, '');
  const pending = await read(key, null);
  if (!pending) throw new AuthError('That code has expired. Ask for a new one.', 400);
  if (pending.tries >= 5) { await del(key); throw new AuthError('Too many wrong codes. Ask for a new one.', 429); }
  if (!same(pending.hash, sha(key + ':' + code))) {
    pending.tries++;
    await write(key, pending, CODE_TTL);
    throw new AuthError('That code isn\'t right. Check the email and try again.', 400);
  }
  await del(key);
  return pending;
}

async function start(rawEmail, ip, rawInvite) {
  if (!mailReady()) throw new AuthError("Email sign-in isn't set up on the server yet. Ask the admin.", 503);
  const email = cleanEmail(rawEmail);
  limit('ip:' + ip, 20, 3600e3, 'Too many sign-in attempts. Try again in an hour.');
  limit('em:' + email, 5, 3600e3, 'Too many codes for this email. Try again in an hour.');
  const data = await read(USERS_KEY, freshUsers());
  const existing = Object.values(data.users).find(u => u.email === email);
  if (existing?.status === 'revoked') throw new AuthError('This account has been turned off. Contact the admin.', 403);
  if (!existing && await isWorkEmail(email)) {
    // A work email only confirms employment; it never signs anyone in.
    if (await workOwner(email)) throw new AuthError('That\'s a work email. Sign in with your personal email instead (the one you use for Waypoint).', 400);
    throw new AuthError(PERSONAL_FIRST, 400);
  }
  // Check the limits before sending a code, so nobody waits for an email that can't work.
  const lim = await limits();
  if (!existing && activeCount(data) >= lim.maxUsers) throw new AuthError(FULL_USERS, 403);
  // New people need an invite code (unless the admin approved their email).
  if (!existing && !(await rules()).emails.includes(email)) {
    if (!cleanInvite(rawInvite)) return { needsInvite: true };
    limit('inv:' + ip, 10, 3600e3, 'Too many invite code tries. Try again in an hour.');
    if (!(await inviteOk(rawInvite))) throw new AuthError(INVITE_BAD, 403);
  }
  const mine = existing ? (existing.sessions || []).length : 0;
  if (!mine && await change(USERS_KEY, freshUsers, KEEP, async d => (await sessionCount(d)) >= lim.maxSessions)) {
    throw new AuthError(FULL_SESSIONS, 403);
  }
  const code = await newCode('au:c:' + sha(email));
  await sendCode(email, code);
  return { sent: true, needsName: !existing };
}

async function verify(rawEmail, rawCode, rawName, ua = '', rawInvite = '') {
  const email = cleanEmail(rawEmail);
  await checkCode('au:c:' + sha(email), rawCode);
  const name = text(rawName, 30);
  const data = await read(USERS_KEY, freshUsers());
  const existing = Object.values(data.users).find(x => x.email === email);
  // Older account still on a work email: prove it's theirs (done), then move it to a personal email.
  if (existing && existing.id !== 'admin' && await isWorkEmail(email)) {
    if (existing.status === 'revoked') throw new AuthError('This account has been turned off. Contact the admin.', 403);
    const ticket = crypto.randomBytes(24).toString('base64url');
    await write('au:m:' + sha(ticket), { userId: existing.id, at: Date.now() }, 30 * 60);
    return { needsPersonal: true, ticket };
  }
  if (!existing) {
    if (!name) throw new AuthError('Enter your name.', 400);
    const r = await rules();
    // Not an approved address: use up an invite code as the account is made.
    if (!r.emails.includes(email)) {
      const c = await useInvite(rawInvite, email, name);
      let user;
      try { user = await createOrTouch(email, name, null); } catch (e) { await releaseInvite(c); throw e; }
      return { token: await newSession(user.id, false, ua), user: await publicFor(user) };
    }
  }
  const user = await createOrTouch(email, name, null);
  return { token: await newSession(user.id, false, ua), user: await publicFor(user) };
}

// Make the account (or touch an existing one). work: { hash, domain } when a work email was confirmed.
async function createOrTouch(email, name, work) {
  return change(USERS_KEY, freshUsers, KEEP, async data => {
    let u = Object.values(data.users).find(x => x.email === email);
    if (u?.status === 'revoked') throw new AuthError('This account has been turned off. Contact the admin.', 403);
    if (!u) {
      if (!name) throw new AuthError('Enter your name.', 400);
      if (Object.keys(data.users).length >= MAX_USERS) throw new AuthError('Sign-ups are full right now.', 503);
      if (activeCount(data) >= (await limits()).maxUsers) throw new AuthError(FULL_USERS, 403);
      if (work && Object.values(data.users).some(x => x.work?.hash === work.hash)) throw new AuthError(WORK_TAKEN, 409);
      u = { id: crypto.randomBytes(6).toString('base64url'), email, name, status: 'active', created: Date.now(), sessions: [] };
      if (work) u.work = { hash: work.hash, domain: work.domain, at: Date.now() };
      data.users[u.id] = u;
    }
    u.lastSeen = Date.now();
    return u;
  });
}

/* ---------- confirm a work email once (new accounts) ---------- */
const WORK_TAKEN = 'That work email is already linked to a Waypoint account. Sign in with that account\'s email instead, or ask the admin.';
async function pendingSignup(ticket) {
  const p = ticket ? await read('au:p:' + sha(String(ticket)), null) : null;
  if (!p) throw new AuthError('This sign-up took too long. Start again with your personal email.', 400);
  return p;
}
// Is this work email already used? (A confirmed hash on an account, or an older account signed up with it.)
async function workOwner(workEmail) {
  const data = await read(USERS_KEY, freshUsers());
  const h = workHash(workEmail);
  return Object.values(data.users).find(u => u.work?.hash === h || u.email === workEmail) || null;
}
async function workStart(ticket, rawWork, ip) {
  await pendingSignup(ticket);
  const work = cleanEmail(rawWork);
  limit('ip:' + ip, 20, 3600e3, 'Too many sign-in attempts. Try again in an hour.');
  limit('em:' + work, 5, 3600e3, 'Too many codes for this email. Try again in an hour.');
  if (!(await isWorkEmail(work))) {
    const r = await rules();
    throw new AuthError(`That isn't an airline work email Waypoint accepts. Use your work address${r.domains.length ? ` (for example name@${r.domains[0]})` : ''}, or ask the admin to approve your personal email.`, 403);
  }
  const owner = await workOwner(work);
  if (owner) throw new AuthError(owner.status === 'revoked' ? 'The account for this work email has been turned off. Contact the admin.' : WORK_TAKEN, 409);
  const code = await newCode('au:wc:' + sha(String(ticket)), { work });
  await sendCode(work, code, 'work');
  return { sent: true };
}
async function workVerify(ticket, rawCode, ua = '') {
  const p = await pendingSignup(ticket);
  const pending = await checkCode('au:wc:' + sha(String(ticket)), rawCode);
  const work = pending.work;
  if (await workOwner(work)) throw new AuthError(WORK_TAKEN, 409);
  const user = await createOrTouch(p.email, p.name, { hash: workHash(work), domain: work.split('@')[1] });
  await del('au:p:' + sha(String(ticket)));
  return { token: await newSession(user.id, false, ua), user: await publicFor(user) };
}

/* ---------- move an older work-email account to a personal email (at sign-in) ---------- */
async function moveTicket(ticket) {
  const m = ticket ? await read('au:m:' + sha(String(ticket)), null) : null;
  if (!m) throw new AuthError('This took too long. Start again with your email.', 400);
  return m;
}
async function moveStart(ticket, rawEmail, ip) {
  const m = await moveTicket(ticket);
  return emailStart(m.userId, rawEmail, ip);
}
async function moveVerify(ticket, rawCode, ua = '') {
  const m = await moveTicket(ticket);
  const { user } = await emailVerify(m.userId, rawCode);
  await del('au:m:' + sha(String(ticket)));
  return { token: await newSession(user.id, false, ua), user };
}

/* ---------- change your sign-in email (to a personal one) ---------- */
async function emailStart(userId, rawEmail, ip) {
  const email = cleanEmail(rawEmail);
  limit('ip:' + ip, 20, 3600e3, 'Too many tries. Try again in an hour.');
  limit('em:' + email, 5, 3600e3, 'Too many codes for this email. Try again in an hour.');
  if (await isWorkEmail(email)) throw new AuthError('Use a personal email (like Gmail, iCloud or Outlook), not a work address.', 400);
  const data = await read(USERS_KEY, freshUsers());
  if (Object.values(data.users).some(u => u.email === email && u.id !== userId)) throw new AuthError('That email is already used by another Waypoint account.', 409);
  const code = await newCode('au:ec:' + sha(userId), { email });
  await sendCode(email, code, 'change');
  return { sent: true };
}
async function emailVerify(userId, rawCode) {
  const pending = await checkCode('au:ec:' + sha(userId), rawCode);
  if (await isWorkEmail(pending.email)) throw new AuthError('Use a personal email.', 400);
  const r = await rules();
  const user = await change(USERS_KEY, freshUsers, KEEP, async data => {
    const u = data.users[userId];
    if (!u) throw new AuthError('Account not found.', 404);
    if (Object.values(data.users).some(x => x.email === pending.email && x.id !== userId)) throw new AuthError('That email is already used by another Waypoint account.', 409);
    // The old work address becomes this account's confirmed work email.
    const oldDomain = u.email.split('@')[1] || '';
    if (!u.work && r.domains.some(d => oldDomain === d || oldDomain.endsWith('.' + d))) u.work = { hash: workHash(u.email), domain: oldDomain, at: u.created };
    u.email = pending.email;
    return u;
  });
  sessionCache.clear();
  return { user: await publicFor(user) };
}

/* ---------- sessions ---------- */
// A plain name for a device from its browser's user-agent: "iPhone · Safari".
function deviceName(ua = '') {
  const u = String(ua);
  const os = /iPhone/.test(u) ? 'iPhone' : /iPad/.test(u) ? 'iPad' : /Android/.test(u) ? 'Android'
    : /Macintosh|Mac OS X/.test(u) ? 'Mac' : /Windows/.test(u) ? 'Windows PC' : /CrOS/.test(u) ? 'Chromebook' : /Linux/.test(u) ? 'Linux' : 'Device';
  const br = /EdgA?\//.test(u) ? 'Edge' : /CriOS|Chrome\//.test(u) ? 'Chrome' : /FxiOS|Firefox\//.test(u) ? 'Firefox'
    : /Safari\//.test(u) ? 'Safari' : /Mobile\//.test(u) ? 'Home Screen app' : '';
  return br ? `${os} · ${br}` : os;
}

// Device limit: when everyone's devices add up to the limit, someone already signed in
// elsewhere swaps out their oldest device; a person with no devices signed in has to wait.
// One account keeps at most PER_PERSON devices (the oldest is signed out).
async function newSession(userId, admin, ua = '') {
  const token = crypto.randomBytes(32).toString('base64url');
  const h = sha(token);
  const ttl = admin ? ADMIN_SESSION_TTL : SESSION_TTL;
  const exp = Date.now() + ttl * 1000;
  const { maxSessions } = await limits();
  const ended = await change(USERS_KEY, freshUsers, KEEP, async data => {
    const u = data.users[userId];
    if (!u) return [];
    const mine = await liveSessions(u);
    let drop = mine.length >= PER_PERSON ? mine.length - PER_PERSON + 1 : 0;
    if (userId !== 'admin' && (await sessionCount(data)) - drop >= maxSessions) {
      if (mine.length - drop <= 0) throw new AuthError(FULL_SESSIONS, 403);
      drop += 1;
    }
    const gone = mine.slice(0, drop).map(e => e.h);
    u.sessions = [...mine.slice(drop), { h, exp, at: Date.now(), name: deviceName(ua) }];
    return gone;
  });
  await Promise.all(ended.map(x => { sessionCache.delete(x); return del('au:s:' + x); }));
  await write('au:s:' + h, { userId, admin, created: Date.now(), expires: exp }, ttl);
  return token;
}

// Your devices: each signed-in browser, which one is this one, and signing one (or all others) out.
const devId = h => h.slice(0, 16);
async function devices(userId, token) {
  const cur = token ? sha(token) : '';
  return change(USERS_KEY, freshUsers, KEEP, async data => {
    const u = data.users[userId];
    if (!u) return [];
    return (await liveSessions(u)).map(e => ({ id: devId(e.h), name: e.name || 'Device', at: e.at || null, current: e.h === cur }))
      .sort((a, b) => (b.current - a.current) || ((b.at || 0) - (a.at || 0)));
  });
}
async function removeDevice(userId, token, id) {
  const cur = token ? sha(token) : '';
  const ended = await change(USERS_KEY, freshUsers, KEEP, async data => {
    const u = data.users[userId];
    if (!u) return [];
    const mine = await liveSessions(u);
    const gone = mine.filter(e => e.h !== cur && (id === 'others' || devId(e.h) === id)).map(e => e.h);
    u.sessions = mine.filter(e => !gone.includes(e.h));
    return gone;
  });
  await Promise.all(ended.map(h => { sessionCache.delete(h); return del('au:s:' + h); }));
  return { ended: ended.length, devices: await devices(userId, token) };
}

const publicUser = u => ({ id: u.id, email: u.email, name: u.name, admin: u.id === 'admin', workDomain: u.work?.domain || null });
// Also says whether the sign-in email is still a work address (older accounts), so Settings can suggest switching.
async function publicFor(u) {
  const out = publicUser(u);
  if (u.id !== 'admin') out.usesWorkEmail = await isWorkEmail(u.email);
  return out;
}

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
      v = { user: await publicFor(u), admin: Boolean(s.admin) };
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
  const s = await read('au:s:' + h, null);
  await del('au:s:' + h);
  if (s?.userId) {
    await change(USERS_KEY, freshUsers, KEEP, data => {
      const u = data.users[s.userId];
      if (u) u.sessions = (u.sessions || []).filter(e => (typeof e === 'string' ? e : e.h) !== h);
    }).catch(() => {});
  }
}

async function rename(userId, rawName) {
  const name = text(rawName, 30);
  if (!name) throw new AuthError('Enter your name.');
  await change(USERS_KEY, freshUsers, KEEP, data => { if (data.users[userId]) data.users[userId].name = name; });
  sessionCache.clear();
  return { name };
}

/* ---------- Face ID / Touch ID sign-in (passkeys) ----------
 * The phone makes a key pair; the private key never leaves it (unlocked with Face ID, Touch ID
 * or the passcode, and synced by iCloud Keychain / Google Password Manager). Waypoint stores only
 * the public key, its id, a use counter and a device name on the account (user.passkeys), so a
 * leak of Waypoint's data can't be used to sign in. Nothing about anyone's face is ever sent.
 * Passkeys belong to the site's address (rpID): moving to a new domain means adding them again.
 */
const b64u = buf => Buffer.from(buf).toString('base64url');
const MAX_PASSKEYS = 10;
async function passkeyOptions(userId, rp) {
  const data = await read(USERS_KEY, freshUsers());
  const u = data.users[userId];
  if (!u || u.id === 'admin') throw new AuthError('Please sign in.', 401);
  if ((u.passkeys || []).length >= MAX_PASSKEYS) throw new AuthError(`You can have up to ${MAX_PASSKEYS} Face ID sign-ins. Remove one first.`, 400);
  const opts = await webauthn.generateRegistrationOptions({
    rpName: 'Waypoint', rpID: rp.id, userName: u.email, userDisplayName: u.name,
    userID: Buffer.from(u.id), attestationType: 'none',
    excludeCredentials: (u.passkeys || []).map(k => ({ id: k.id, transports: k.transports })),
    authenticatorSelection: { residentKey: 'required', userVerification: 'required' },
  });
  await write('au:ch:r:' + userId, { challenge: opts.challenge }, 5 * 60);
  return opts;
}
async function passkeyRegister(userId, response, rp, deviceName) {
  const ch = await read('au:ch:r:' + userId, null);
  if (!ch) throw new AuthError('That took too long. Try again.', 400);
  await del('au:ch:r:' + userId);
  let v;
  try {
    v = await webauthn.verifyRegistrationResponse({
      response, expectedChallenge: ch.challenge, expectedOrigin: rp.origin, expectedRPID: rp.id, requireUserVerification: true,
    });
  } catch (e) { throw new AuthError(`Face ID setup didn't work: ${e.message}`, 400); }
  if (!v.verified) throw new AuthError("Face ID setup didn't work. Try again.", 400);
  const c = v.registrationInfo.credential;
  const key = { id: c.id, pk: b64u(c.publicKey), counter: c.counter || 0, transports: c.transports || [],
    name: text(deviceName, 40) || 'Device', at: Date.now(), used: null, synced: Boolean(v.registrationInfo.credentialBackedUp) };
  await change(USERS_KEY, freshUsers, KEEP, data => {
    const u = data.users[userId];
    if (!u) throw new AuthError('Account not found.', 404);
    u.passkeys = [...(u.passkeys || []).filter(k => k.id !== key.id), key].slice(-MAX_PASSKEYS);
  });
  return passkeyList(userId);
}
async function passkeyList(userId) {
  const data = await read(USERS_KEY, freshUsers());
  return (data.users[userId]?.passkeys || []).map(k => ({ id: k.id, name: k.name, at: k.at, used: k.used, synced: k.synced }));
}
async function passkeyRemove(userId, id) {
  await change(USERS_KEY, freshUsers, KEEP, data => {
    const u = data.users[userId];
    if (u) u.passkeys = (u.passkeys || []).filter(k => k.id !== id);
  });
  return passkeyList(userId);
}
// Sign in: any passkey for this site (the phone shows its own list). cid ties the reply to its challenge.
async function passkeyLoginOptions(rp, ip) {
  limit('pk:' + ip, 30, 3600e3, 'Too many sign-in attempts. Try again in an hour.');
  const opts = await webauthn.generateAuthenticationOptions({ rpID: rp.id, userVerification: 'required' });
  const cid = crypto.randomBytes(16).toString('base64url');
  await write('au:ch:a:' + cid, { challenge: opts.challenge }, 5 * 60);
  return { ...opts, cid };
}
async function passkeyLogin(cid, response, rp, ua = '') {
  const ch = cid ? await read('au:ch:a:' + String(cid), null) : null;
  if (!ch) throw new AuthError('That took too long. Try again.', 400);
  await del('au:ch:a:' + String(cid));
  const data = await read(USERS_KEY, freshUsers());
  const credId = String(response?.id || '');
  const u = Object.values(data.users).find(x => (x.passkeys || []).some(k => k.id === credId));
  const key = u?.passkeys.find(k => k.id === credId);
  if (!u || !key) throw new AuthError('This Face ID sign-in isn\'t linked to a Waypoint account any more. Sign in with your email, then turn on Face ID again in Settings.', 404);
  if (u.status !== 'active') throw new AuthError('This account has been turned off. Contact the admin.', 403);
  let v;
  try {
    v = await webauthn.verifyAuthenticationResponse({
      response, expectedChallenge: ch.challenge, expectedOrigin: rp.origin, expectedRPID: rp.id, requireUserVerification: true,
      credential: { id: key.id, publicKey: Buffer.from(key.pk, 'base64url'), counter: key.counter, transports: key.transports },
    });
  } catch (e) { throw new AuthError(`Face ID sign-in didn't work: ${e.message}`, 400); }
  if (!v.verified) throw new AuthError("Face ID sign-in didn't work. Try again or use your email.", 400);
  await change(USERS_KEY, freshUsers, KEEP, d => {
    const k = d.users[u.id]?.passkeys?.find(x => x.id === credId);
    if (k) { k.counter = v.authenticationInfo.newCounter; k.used = Date.now(); }
    if (d.users[u.id]) d.users[u.id].lastSeen = Date.now();
  });
  return { token: await newSession(u.id, false, ua), user: await publicFor(u) };
}

/* ---------- admin ---------- */
async function adminLogin(password, ip, ua = '') {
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
  return { token: await newSession('admin', true, ua), user: publicUser(data.users.admin) };
}

async function listUsers() {
  return change(USERS_KEY, freshUsers, KEEP, async data => {
    const out = [];
    for (const u of people(data)) {
      out.push({ id: u.id, email: u.email, name: u.name, status: u.status, created: u.created, lastSeen: u.lastSeen || null,
        devices: (await liveSessions(u)).length, workDomain: u.work?.domain || null, passkeys: (u.passkeys || []).length });
    }
    return out.sort((a, b) => (b.lastSeen || b.created) - (a.lastSeen || a.created));
  });
}

// Admin: sign one person out on every device (they can sign back in).
async function signOutAll(id) {
  const ended = await change(USERS_KEY, freshUsers, KEEP, data => {
    const u = data.users[id];
    if (!u) throw new AuthError('Account not found.', 404);
    const s = (u.sessions || []).map(e => (typeof e === 'string' ? e : e.h));
    u.sessions = [];
    return s;
  });
  await Promise.all(ended.map(h => del('au:s:' + h)));
  sessionCache.clear();
  return { ok: true, ended: ended.length };
}

async function setStatus(id, status) {
  if (id === 'admin') throw new AuthError("The admin account can't be changed here.");
  const ended = await change(USERS_KEY, freshUsers, KEEP, data => {
    const u = data.users[id];
    if (!u) throw new AuthError('Account not found.', 404);
    u.status = status;
    const s = status === 'revoked' ? (u.sessions || []).map(e => (typeof e === 'string' ? e : e.h)) : [];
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
    return (u.sessions || []).map(e => (typeof e === 'string' ? e : e.h));
  });
  await Promise.all(ended.map(h => del('au:s:' + h)));
  sessionCache.clear();
  return { ok: true };
}

// Travel companions: find an active member by their sign-in email (never returns the email).
async function findByEmail(raw) {
  let email;
  try { email = cleanEmail(raw); } catch { return null; }
  const data = await read(USERS_KEY, freshUsers());
  const u = Object.values(data.users).find(x => x.email === email && x.status === 'active' && x.id !== 'admin');
  return u ? { id: u.id, name: u.name } : null;
}
// Everyone's account ids (the daily clean-up of old seat numbers, lib/seen.js).
async function allIds() { return people(await read(USERS_KEY, freshUsers())).map(u => u.id); }
async function activeIds(ids) {
  const data = await read(USERS_KEY, freshUsers());
  return ids.filter(id => data.users[id]?.status === 'active');
}

async function getRules() { return rules(); }
async function setRules(body) {
  const domains = [...new Set((Array.isArray(body?.domains) ? body.domains : []).map(d => String(d).trim().toLowerCase().replace(/^@/, ''))
    .filter(d => /^[a-z0-9-]+(\.[a-z0-9-]+)+$/.test(d)))].slice(0, 100);
  const emails = [...new Set((Array.isArray(body?.emails) ? body.emails : []).map(e => String(e).trim().toLowerCase())
    .filter(e => /^[^\s@]+@[a-z0-9-]+(\.[a-z0-9-]+)+$/.test(e)))].slice(0, 500);
  const r = { domains, emails };
  await write(RULES_KEY, r, KEEP);
  return r;
}

module.exports = {
  AuthError, start, verify, checkInvite, createInvite, listInvites, deleteInvite, workStart, workVerify, emailStart, emailVerify, moveStart, moveVerify, session,
  findByEmail, activeIds, allIds, passkeyOptions, passkeyRegister, passkeyList, passkeyRemove, passkeyLoginOptions, passkeyLogin, endSession, rename,
  adminLogin, listUsers, setStatus, removeUser, getRules, setRules, usage, setLimits, signOutAll, devices, removeDevice,
  sendMail, mailReady,
  status: () => ({ mail: mailReady(), admin: Boolean(ADMIN_PASSWORD), persistent: store.enabled }),
};

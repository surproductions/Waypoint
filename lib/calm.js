'use strict';
/*
 * How loudly a notification arrives (Dec 2026). Every flight alert used to be marked urgent; Apple keeps that for
 * things "happening now or within an hour", and an app that shouts about everything gets switched off. Four levels:
 *   urgent  shows even through a Focus (Apple: time-sensitive): your flight leaves within the hour and something
 *           changed, or it's cancelled and was leaving within 4 hours
 *   normal  banner and sound
 *   silent  no sound and no lit screen, it waits in Notification Center (Apple: passive): took off, landed
 *   off     the person switched that kind off: it only goes in the bell, already read
 * prefs.alerts (lib/prefs.js) = { off: [kinds], quiet: { from: "22:00", to: "07:00" }, tz }. In quiet hours everything
 * arrives silently, except what can't wait: anything urgent, a cancelled flight, or news about one that leaves within
 * 4 hours. Reminders to check loads aren't news, so of those only the last call still rings.
 * The iPhone app sets its own reminders with the same rules (ios/Waypoint/Calm.swift): keep the two in step.
 */
const KINDS = ['flight', 'moves', 'backup', 'trip', 'fare', 'news'];
/* flight  delays, gate changes, cancellations, another plane
   moves   took off, landed
   backup  which backup to try, a connection that gets tight or will be missed
   trip    travel companions: a shared trip, got on / didn't get on
   fare    a ticket price dropped
   news    a notice from Waypoint
   Two more have a switch of their own: reminders to check loads (prefs lastCall) and load requests (Requests →
   Notify me, lib/requests.js setPush). Answers from support always arrive. */

const HOUR = 3600e3;
const LOUD = { off: 0, silent: 1, normal: 2, urgent: 3 };

// The bell's kinds (lib/inbox.js) in these words. Not listed = no switch here.
const OF_BELL = { trip: 'trip', fare: 'fare', news: 'news' };

const minutes = t => { const m = /^([01]\d|2[0-3]):([0-5]\d)$/.exec(String(t || '')); return m ? Number(m[1]) * 60 + Number(m[2]) : null; };

// Is it quiet hours on this person's clock? Without a time zone nobody knows, so no.
function isQuiet(alerts, now = Date.now()) {
  const from = minutes(alerts?.quiet?.from), to = minutes(alerts?.quiet?.to);
  if (from == null || to == null || from === to || !alerts.tz) return false;
  let at;
  try {
    at = minutes(new Intl.DateTimeFormat('en-GB', { timeZone: alerts.tz, hour: '2-digit', minute: '2-digit', hourCycle: 'h23' }).format(new Date(now)));
  } catch { return false; }
  if (at == null) return false;
  return from < to ? at >= from && at < to : at >= from || at < to;
}

const isOn = (alerts, kind) => !kind || !(alerts?.off || []).includes(kind);

/*
 * note: { kind (one of KINDS, or none), leaves (when the flight leaves now, ms), cancelled, reminder ('day' | '3h' | 'last') }.
 * alerts: prefs.alerts of the person it goes to.
 */
function level(note, alerts, now = Date.now()) {
  const { kind = null, leaves = null, cancelled = false, reminder = '' } = note || {};
  if (!isOn(alerts, kind)) return 'off';
  const wait = Number.isFinite(leaves) && leaves > 0 ? leaves - now : null; // ms until it leaves (below 0: it's gone)
  const within = h => wait != null && wait > -0.5 * HOUR && wait <= h * HOUR;
  const flying = kind === 'flight' || kind === 'backup';
  let out = 'normal';
  if (kind === 'moves') out = 'silent';
  else if (reminder) out = reminder === 'last' ? 'urgent' : 'normal';
  else if (flying && within(cancelled ? 4 : 1)) out = 'urgent';
  if (out === 'normal' && isQuiet(alerts, now) && !(!reminder && (cancelled || (flying && within(4))))) out = 'silent';
  return out;
}

// Several things in one notification ("Gate B12. Delayed 30 min"): as loud as the loudest of them.
const loudest = levels => levels.reduce((a, b) => (LOUD[b] > LOUD[a] ? b : a), 'off');

// What a phone may save. Only known kinds and real times; the time zone only while quiet hours are on.
function clean(patch, before) {
  const bad = m => Object.assign(new Error(m), { status: 400 });
  if (!patch || typeof patch !== 'object' || Array.isArray(patch)) throw bad('Notification settings are missing.');
  const next = { off: (before?.off || []).filter(k => KINDS.includes(k)), quiet: before?.quiet || null, tz: before?.tz || null };
  if (patch.off !== undefined) {
    if (!Array.isArray(patch.off)) throw bad('Notification settings are missing.');
    next.off = KINDS.filter(k => patch.off.includes(k));
  }
  if (patch.quiet === null) next.quiet = null;
  else if (patch.quiet !== undefined) {
    const from = minutes(patch.quiet.from), to = minutes(patch.quiet.to);
    if (from == null || to == null) throw bad('Quiet hours need a start and an end time.');
    if (from === to) throw bad('Quiet hours need two different times.');
    next.quiet = { from: patch.quiet.from, to: patch.quiet.to };
  }
  if (patch.tz !== undefined && patch.tz !== null) {
    try { new Intl.DateTimeFormat('en-US', { timeZone: String(patch.tz) }); } catch { throw bad("Waypoint doesn't know that time zone."); }
    next.tz = String(patch.tz).slice(0, 60);
  }
  if (!next.quiet) next.tz = null;
  return Object.fromEntries(Object.entries(next).filter(([, v]) => (Array.isArray(v) ? v.length : v)));
}

module.exports = { KINDS, OF_BELL, level, loudest, isQuiet, isOn, clean };

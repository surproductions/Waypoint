'use strict';
/** A day, written one way everywhere people read it: "Wed, Dec 23" (the website's dayLabel, the app's Day.label). */
module.exports = iso => {
  const d = new Date(`${iso}T12:00:00Z`);
  return Number.isNaN(d.getTime()) ? String(iso || '')
    : d.toLocaleDateString('en-US', { weekday: 'short', month: 'short', day: 'numeric', timeZone: 'UTC' });
};

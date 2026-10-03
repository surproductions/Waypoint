'use strict';
/*
 * Check route results against the airline's dated schedule (AeroDataBox
 * departures from the origin for that day). AirLabs only knows a weekly
 * pattern per flight, so seasonal retimes and dropped days slip through.
 * The first flight of each itinerary is corrected or removed; later flights
 * keep their AirLabs times.
 */

function buildSchedule(flights) {
  const map = new Map();
  for (const f of flights) {
    if (!f.flight || !f.arr || !Number.isFinite(f.depUtc)) continue;
    map.set(`${f.flight}|${f.arr}`, f);
  }
  return map;
}

function verifyItineraries(itineraries, schedule, { minConnect, maxHours, notBefore }) {
  let corrected = 0;
  let removed = 0;
  const out = [];
  for (const it of itineraries) {
    const leg = it.legs[0];
    const numbers = [leg.flight, leg.codeshareOf, ...(leg.alsoSoldAs || [])].filter(Boolean);
    const s = numbers.map(n => schedule.get(`${n}|${leg.arr}`)).find(Boolean);
    if (!s) { removed++; continue; } // not operating that day

    if (s.depUtc === leg.depAbs) {
      leg.verified = 'match';
      out.push(it);
      continue;
    }

    // The airline flies it at a different time: correct it and re-check the trip.
    const arrAbs = Number.isFinite(s.arrUtc) ? s.arrUtc : s.depUtc + leg.duration * 60000;
    const next = it.legs[1];
    if (s.depUtc < notBefore) { removed++; continue; }
    if (next && next.depAbs - arrAbs < minConnect * 60000) { removed++; continue; }
    const lastArr = next ? it.legs[it.legs.length - 1].arrAbs : arrAbs;
    if (lastArr - s.depUtc > maxHours * 3600000) { removed++; continue; }

    leg.airlabsDep = leg.depTime;
    leg.verified = 'corrected';
    leg.depAbs = s.depUtc;
    leg.arrAbs = arrAbs;
    leg.depTime = s.depTime;
    leg.depDate = s.depDate || leg.depDate;
    if (s.arrTime) {
      leg.arrTime = s.arrTime;
      leg.arrDate = s.arrDate || leg.arrDate;
      leg.arrUtc = false;
    }
    leg.duration = Math.round((arrAbs - s.depUtc) / 60000);
    it.depAbs = s.depUtc;
    it.totalMin = Math.round((lastArr - s.depUtc) / 60000);
    if (next) it.layovers[0].minutes = Math.round((next.depAbs - arrAbs) / 60000);
    corrected++;
    out.push(it);
  }
  out.sort((a, b) => a.totalMin - b.totalMin || a.depAbs - b.depAbs);
  return { itineraries: out, corrected, removed };
}

module.exports = { buildSchedule, verifyItineraries };

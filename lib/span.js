/**
 * A length of time, written one way everywhere in Waypoint: "24 min", "2h", "2h 1m" (the website's fmtDur in
 * public/app.jsx and the app's Clock.span do the same).
 */
module.exports = function span(min) {
  const t = Math.max(0, Math.round(Number(min) || 0));
  const h = Math.floor(t / 60), m = t % 60;
  return h ? (m ? `${h}h ${m}m` : `${h}h`) : `${m} min`;
};

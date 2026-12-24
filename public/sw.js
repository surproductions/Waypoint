// Waypoint service worker: shows flight alerts and opens the flight on tap, and keeps the app's
// own files on the phone so Waypoint opens with no signal (gates, jet bridges). Waypoint's files
// are network-first (a new deploy shows up at once) with the saved copy as the fallback; the
// React scripts from cdnjs and airline logos are cache-first. Other /api calls are never
// cached here (the app keeps its own copies of what it needs).
const SHELL_CACHE = 'wp-shell-v2';
const CDN = [
  'https://cdnjs.cloudflare.com/ajax/libs/react/18.2.0/umd/react.production.min.js',
  'https://cdnjs.cloudflare.com/ajax/libs/react-dom/18.2.0/umd/react-dom.production.min.js',
];
const SHELL = ['/', '/app.js', '/styles.css', '/manifest.json', '/icon.svg', '/apple-touch-icon.png'];
const NETWORK_FIRST = /^\/(app\.jsx?|styles\.css|manifest\.json|icon\.svg|apple-touch-icon\.png|lounges\.json|index\.html)?$|^\/api\/(airports|airlines)\/list/;

self.addEventListener('install', e => {
  e.waitUntil(caches.open(SHELL_CACHE).then(c => Promise.all([
    ...SHELL.map(u => c.add(u).catch(() => {})),
    ...CDN.map(u => fetch(u, { mode: 'no-cors' }).then(r => c.put(u, r)).catch(() => {})),
  ])).then(() => self.skipWaiting()));
});
self.addEventListener('activate', e => e.waitUntil((async () => {
  for (const k of await caches.keys()) if (k.startsWith('wp-shell-') && k !== SHELL_CACHE) await caches.delete(k);
  await self.clients.claim();
})()));

self.addEventListener('fetch', event => {
  const req = event.request;
  if (req.method !== 'GET') return;
  const url = new URL(req.url);
  const same = url.origin === self.location.origin;
  if (!same && CDN.includes(url.href)) {
    event.respondWith(caches.match(url.href).then(hit => hit || fetch(req).then(r => {
      const copy = r.clone(); caches.open(SHELL_CACHE).then(c => c.put(url.href, copy)); return r;
    })));
    return;
  }
  if (!same) return;
  if (url.pathname.startsWith('/api/logo/')) {
    event.respondWith(caches.match(req).then(hit => hit || fetch(req).then(r => {
      if (r.ok) { const copy = r.clone(); caches.open(SHELL_CACHE).then(c => c.put(req, copy)); }
      return r;
    })));
    return;
  }
  const page = req.mode === 'navigate';
  if (page || NETWORK_FIRST.test(url.pathname)) {
    const key = page ? '/' : req;
    event.respondWith(fetch(req).then(r => {
      if (r.ok) { const copy = r.clone(); caches.open(SHELL_CACHE).then(c => c.put(key, copy)); }
      return r;
    }).catch(() => caches.match(key, { ignoreSearch: true }).then(hit => hit || Response.error())));
  }
});

self.addEventListener('push', event => {
  let data = {};
  try { data = event.data ? event.data.json() : {}; } catch { data = { title: 'Waypoint', body: event.data?.text() }; }
  event.waitUntil(Promise.all([
    self.registration.showNotification(data.title || 'Waypoint', {
      body: data.body || '',
      tag: data.tag,
      silent: data.silent === true, // took off, landed, quiet hours (lib/calm.js)
      data: { url: data.url || '/' },
    }),
    updateBadge(),
  ]));
});

// The red number on the Home Screen icon = unread notifications in the bell (unless turned off in Settings).
// Read a moment after the push, since the bell's copy is saved alongside it.
async function updateBadge() {
  if (!self.navigator || !('setAppBadge' in self.navigator)) return;
  try {
    await new Promise(r => setTimeout(r, 1500));
    const r = await fetch('/api/inbox', { credentials: 'same-origin', cache: 'no-store' });
    if (!r.ok) return;
    const d = await r.json();
    const n = d.badge !== false ? d.unread || 0 : 0;
    await (n ? self.navigator.setAppBadge(n) : self.navigator.clearAppBadge());
  } catch {}
}

self.addEventListener('notificationclick', event => {
  event.notification.close();
  const url = event.notification.data?.url || '/';
  event.waitUntil((async () => {
    const all = await self.clients.matchAll({ type: 'window', includeUncontrolled: true });
    for (const c of all) {
      if ('focus' in c) { await c.navigate(url).catch(() => {}); return c.focus(); }
    }
    return self.clients.openWindow(url);
  })());
});

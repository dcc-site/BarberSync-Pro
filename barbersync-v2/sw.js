/* Service worker BarberSync Pro — jaringan dulu, cache hanya sebagai cadangan.
   Permintaan ke Supabase dan CDN tidak disentuh, jadi data selalu terbaru. */
// Setiap rilis: naikkan CACHE di sini DAN "version" di version.json (nilainya sama),
// lalu tulis catatan singkat di "note" version.json. Aplikasi yang sedang terbuka akan
// menampilkan tawaran "Muat Ulang" begitu version.json berubah.
const CACHE = 'barbersync-shell-v64';
const SHELL = ['./', './index.html', './config.js', './css/app.css', './js/sw-register.js', './js/logo.js', './js/backend.js', './js/app.js', './manifest.webmanifest', './icons/icon-192.png', './icons/icon-512.png'];

self.addEventListener('install', (e) => {
  e.waitUntil(caches.open(CACHE).then((c) => c.addAll(SHELL)).then(() => self.skipWaiting()));
});

self.addEventListener('activate', (e) => {
  e.waitUntil(
    caches.keys()
      .then((keys) => Promise.all(keys.filter((k) => k !== CACHE).map((k) => caches.delete(k))))
      .then(() => self.clients.claim())
  );
});

self.addEventListener('fetch', (e) => {
  const req = e.request;
  if (req.method !== 'GET') return;
  const u = new URL(req.url);
  if (u.origin !== self.location.origin) return;
  if (u.pathname.endsWith('/version.json')) return; // pemeriksaan versi: selalu ke server, tidak disimpan
  e.respondWith(
    fetch(req)
      .then((res) => {
        if (res && res.ok) {
          const copy = res.clone();
          caches.open(CACHE).then((c) => c.put(req, copy));
        }
        return res;
      })
      .catch(() => caches.match(req).then((r) => r || caches.match('./index.html')))
  );
});

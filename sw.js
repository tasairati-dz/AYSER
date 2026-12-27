// AYSER PWA service worker
// Navigation documents are network-only: never replay an old merchant dashboard
// over a newer app shell during refresh or a transient connection failure.
const CACHE_VERSION = 'ayser-v2026-12-27-3';
const PRECACHE = [
  '/manifest.json',
  '/ayser-brand.webp',
  '/ayser-icon-192.svg?v=10',
  '/ayser-icon-512.svg?v=10',
  '/ayser-icon.jpg?v=7',
  '/apple-touch-icon.jpg?v=5'
];

self.addEventListener('install', (event) => {
  event.waitUntil(
    caches.open(CACHE_VERSION)
      .then((cache) => cache.addAll(PRECACHE))
      .catch(() => {})
  );
  self.skipWaiting();
});

self.addEventListener('activate', (event) => {
  event.waitUntil(
    caches.keys()
      .then((keys) => Promise.all(
        keys.filter((key) => key.startsWith('ayser-') && key !== CACHE_VERSION)
          .map((key) => caches.delete(key))
      ))
      .then(() => self.clients.claim())
  );
});

self.addEventListener('message', (event) => {
  if (event.data === 'SKIP_WAITING') self.skipWaiting();
});

self.addEventListener('fetch', (event) => {
  const req = event.request;
  if (req.method !== 'GET') return;
  const url = new URL(req.url);
  if (url.origin !== self.location.origin) return;

  if (req.mode === 'navigate') {
    event.respondWith(
      fetch(req, { cache: 'no-store' }).catch(() => new Response(
        '<!doctype html><html lang="ar" dir="rtl"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>AYSER</title><body style="font-family:system-ui;padding:2rem;text-align:center;background:#f8fafc;color:#10243f"><h2>تعذر الاتصال بالإنترنت</h2><p>تحقق من اتصالك ثم أعد تحميل AYSER.</p></body></html>',
        { status: 503, headers: { 'Content-Type': 'text/html; charset=utf-8', 'Cache-Control': 'no-store' } }
      ))
    );
    return;
  }

  const isStaticAsset = /\\.(?:js|css|png|jpe?g|webp|svg|ico|woff2?|ttf)$/i.test(url.pathname);
  if (!isStaticAsset) return;

  event.respondWith(
    fetch(req).then((response) => {
      if (response && response.ok) {
        const copy = response.clone();
        caches.open(CACHE_VERSION).then((cache) => cache.put(req, copy)).catch(() => {});
      }
      return response;
    }).catch(() => caches.match(req).then((cached) => cached || Response.error()))
  );
});

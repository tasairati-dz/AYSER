
importScripts("https://cdn.onesignal.com/sdks/web/v16/OneSignalSDK.sw.js");

// تحديث رقم النسخة لإجبار المتصفح على تحميل الكاش الجديد
const CACHE_VERSION = 'ayser-v2026-12-23-5';

const PRECACHE = [
  '/',
  '/index.htm',
  '/download.html',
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
      .then((keys) =>
        Promise.all(
          keys
            .filter((key) => key !== CACHE_VERSION)
            .map((key) => caches.delete(key))
        )
      )
      .then(() => self.clients.claim())
  );
});

self.addEventListener('message', (event) => {
  if (event.data === 'SKIP_WAITING') {
    self.skipWaiting();
  }
});

// الشبكة أولاً، ثم الكاش عند انقطاع الإنترنت
self.addEventListener('fetch', (event) => {
  const req = event.request;

  if (req.method !== 'GET') return;

  const url = new URL(req.url);

  if (url.origin !== self.location.origin) return;

  event.respondWith(
    fetch(req)
      .then((response) => {
        if (response && response.ok) {
          const copy = response.clone();

          caches.open(CACHE_VERSION)
            .then((cache) => cache.put(req, copy))
            .catch(() => {});
        }

        return response;
      })
      .catch(() =>
        caches.match(req).then((cached) => {
          if (cached) return cached;

          if (req.mode === 'navigate') {
            return caches.match('/index.htm');
          }

          return undefined;
        })
      )
  );
});

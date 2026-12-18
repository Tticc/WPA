const SW_CACHE_SHELL = 'ncr-shell-__UI_BUILD_HASH__';
const SW_CACHE_DATA = 'ncr-data-__UI_BUILD_HASH__';
const SHELL_URLS = [
  '/',
  '/cache-shell',
  '/manifest.json',
  '/apple-touch-icon.png?v=2',
  '/icon-192.png?v=2',
  '/icon-512.png?v=2'
];

self.addEventListener('install', (event) => {
  event.waitUntil(
    caches.open(SW_CACHE_SHELL)
      .then((cache) => cache.addAll(SHELL_URLS.map((u) => new Request(u, { cache: 'reload' }))))
      .then(() => self.skipWaiting())
      .catch(() => self.skipWaiting())
  );
});

self.addEventListener('activate', (event) => {
  event.waitUntil(
    caches.keys().then((keys) => Promise.all(
      keys.filter((k) => k !== SW_CACHE_SHELL && k !== SW_CACHE_DATA)
          .map((k) => caches.delete(k))
    )).then(() => self.clients.claim())
  );
});

function fetchWithTimeout(request, timeoutMs) {
  if (typeof AbortController === 'undefined') {
    return fetch(request);
  }
  const ctrl = new AbortController();
  const tid = setTimeout(() => ctrl.abort(), timeoutMs);
  return fetch(request, { signal: ctrl.signal }).finally(() => clearTimeout(tid));
}

self.addEventListener('fetch', (event) => {
  const req = event.request;
  if (req.method !== 'GET') return;
  const url = new URL(req.url);
  if (url.origin !== self.location.origin) return;

  // 静态图标与清单：缓存优先 + 后台更新
  if (url.pathname === '/manifest.json' || url.pathname.endsWith('.png')) {
    event.respondWith(
      caches.match(req).then((cached) => {
        const net = fetch(req).then((resp) => {
          if (resp && resp.ok) {
            const copy = resp.clone();
            caches.open(SW_CACHE_SHELL).then((c) => c.put(req, copy));
          }
          return resp;
        }).catch(() => cached);
        return cached || net;
      })
    );
    return;
  }

  // 页面导航：4.5 秒网络优先（兼容跨洋 Tailscale 延迟），超时或断网立即回退本地 Shell（零白屏）
  if (req.mode === 'navigate') {
    event.respondWith(
      fetchWithTimeout(req, 4500).then((resp) => {
        if (resp && resp.ok) {
          if (url.pathname === '/' || url.pathname === '/index.html') {
            const copy = resp.clone();
            caches.open(SW_CACHE_SHELL).then((c) => c.put('/', copy));
          } else if (url.pathname === '/vocab') {
            const copy = resp.clone();
            caches.open(SW_CACHE_DATA).then((c) => c.put('/vocab', copy));
          } else if (url.pathname === '/book') {
            const copy = resp.clone();
            caches.open(SW_CACHE_DATA).then((c) => c.put(req, copy));
          }
        }
        return resp;
      }).catch(async () => {
        if (url.pathname === '/cache' || url.pathname === '/cache-shell' || url.pathname === '/read') {
          const shell = await caches.match('/cache-shell');
          if (shell) return shell;
        }
        if (url.pathname === '/vocab') {
          const cachedVocab = await caches.match('/vocab');
          if (cachedVocab) return cachedVocab;
        }
        if (url.pathname === '/book') {
          const cachedToc = await caches.match(req);
          if (cachedToc) return cachedToc;
        }
        const home = await caches.match('/');
        if (home) return home;
        return new Response('<h3>当前离线，请联网后打开一次书架以激活离线缓存</h3>', {
          status: 503,
          headers: { 'Content-Type': 'text/html; charset=utf-8' }
        });
      })
    );
    return;
  }

  // 书架与目录列表 API：3 秒网络优先，离线回退缓存
  if (url.pathname === '/api/books' || url.pathname === '/api/book') {
    event.respondWith(
      fetchWithTimeout(req, 3000).then((resp) => {
        if (resp && resp.ok) {
          const copy = resp.clone();
          caches.open(SW_CACHE_DATA).then((c) => c.put(req, copy));
        }
        return resp;
      }).catch(() => caches.match(req))
    );
  }
});

self.addEventListener('push', (event) => {
  let payload = {};
  try {
    payload = event.data ? event.data.json() : {};
  } catch (err) {
    payload = { body: event.data ? event.data.text() : '' };
  }
  const title = payload.title || 'WPA';
  const options = {
    body: payload.body || '收到一条测试推送通知',
    icon: '/icon-192.png?v=2',
    badge: '/icon-192.png?v=2',
    tag: payload.tag || 'ncr-push',
    renotify: true,
    data: { url: payload.url || '/' }
  };
  event.waitUntil(self.registration.showNotification(title, options));
});

self.addEventListener('notificationclick', (event) => {
  event.notification.close();
  const targetPath = (event.notification && event.notification.data && event.notification.data.url) || '/';
  const targetUrl = new URL(targetPath, self.location.origin).href;
  event.waitUntil(
    clients.matchAll({ type: 'window', includeUncontrolled: true }).then((winClients) => {
      for (const client of winClients) {
        if (client.url && client.url.startsWith(self.location.origin) && 'focus' in client) {
          if ('navigate' in client) {
            return client.navigate(targetUrl).then(() => client.focus()).catch(() => client.focus());
          }
          return client.focus();
        }
      }
      if (clients.openWindow) return clients.openWindow(targetUrl);
    })
  );
});

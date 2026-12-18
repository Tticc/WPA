(function(){
  var DB_NAME = 'ncr_offline_v1';
  var DB_VER = 1;
  var PENDING_KEY = 'ncr_pending_progress_v1';
  var BOOKS_SNAP_KEY = 'ncr_books_snapshot_v1';
  var MAX_CHAPTERS = 600;
  var dbPromise = null;

  function openDb() {
    if (dbPromise) return dbPromise;
    if (typeof indexedDB === 'undefined') {
      dbPromise = Promise.resolve(null);
      return dbPromise;
    }
    dbPromise = new Promise(function(resolve) {
      try {
        var req = indexedDB.open(DB_NAME, DB_VER);
        req.onupgradeneeded = function(e) {
          var db = e.target.result;
          if (!db.objectStoreNames.contains('chapters')) {
            var chStore = db.createObjectStore('chapters', { keyPath: 'chapter_url' });
            chStore.createIndex('by_book', 'book_key', { unique: false });
          }
          if (!db.objectStoreNames.contains('books')) {
            db.createObjectStore('books', { keyPath: 'book_key' });
          }
        };
        req.onsuccess = function(e) { resolve(e.target.result); };
        req.onerror = function() { resolve(null); };
      } catch (err) {
        resolve(null);
      }
    });
    return dbPromise;
  }

  function saveChapters(list) {
    if (!Array.isArray(list) || !list.length) return Promise.resolve(0);
    return openDb().then(function(db) {
      if (!db) return 0;
      return new Promise(function(resolve) {
        try {
          var tx = db.transaction('chapters', 'readwrite');
          var store = tx.objectStore('chapters');
          var now = Date.now();
          var saved = 0;
          list.forEach(function(item) {
            if (!item || !item.chapter_url || item.is_shell) return;
            var rec = Object.assign({}, item, {
              cached_at: item.cached_at || now,
              accessed_at: now
            });
            store.put(rec);
            saved++;
          });
          tx.oncomplete = function() {
            trimChapters(db).then(function() { resolve(saved); });
          };
          tx.onerror = function() { resolve(saved); };
        } catch (err) {
          resolve(0);
        }
      });
    });
  }

  function trimChapters(db) {
    return new Promise(function(resolve) {
      try {
        var tx = db.transaction('chapters', 'readwrite');
        var store = tx.objectStore('chapters');
        var cntReq = store.count();
        cntReq.onsuccess = function() {
          var total = cntReq.result || 0;
          if (total <= MAX_CHAPTERS) { resolve(); return; }
          var allReq = store.getAll();
          allReq.onsuccess = function() {
            var items = allReq.result || [];
            items.sort(function(a, b) { return (a.accessed_at || 0) - (b.accessed_at || 0); });
            var removeCount = items.length - MAX_CHAPTERS;
            for (var i = 0; i < removeCount; i++) {
              store.delete(items[i].chapter_url);
            }
            resolve();
          };
          allReq.onerror = function() { resolve(); };
        };
        cntReq.onerror = function() { resolve(); };
      } catch (err) {
        resolve();
      }
    });
  }

  function getChapter(url) {
    if (!url) return Promise.resolve(null);
    return openDb().then(function(db) {
      if (!db) return null;
      return new Promise(function(resolve) {
        try {
          var tx = db.transaction('chapters', 'readonly');
          var req = tx.objectStore('chapters').get(url);
          req.onsuccess = function() { resolve(req.result || null); };
          req.onerror = function() { resolve(null); };
        } catch (err) {
          resolve(null);
        }
      });
    });
  }

  function getBookChapters(bookKey) {
    if (!bookKey) return Promise.resolve([]);
    return openDb().then(function(db) {
      if (!db) return [];
      return new Promise(function(resolve) {
        try {
          var tx = db.transaction('chapters', 'readonly');
          var idx = tx.objectStore('chapters').index('by_book');
          var req = idx.getAll(bookKey);
          req.onsuccess = function() {
            var list = req.result || [];
            list.sort(function(a, b) { return (a.chapter_index || 0) - (b.chapter_index || 0); });
            resolve(list);
          };
          req.onerror = function() { resolve([]); };
        } catch (err) {
          resolve([]);
        }
      });
    });
  }

  function getLatestChapterForBook(bookKey) {
    return getBookChapters(bookKey).then(function(list) {
      if (!list.length) return null;
      try {
        var rawP = localStorage.getItem(PENDING_KEY);
        var pending = rawP ? JSON.parse(rawP) : {};
        if (pending && pending[bookKey] && pending[bookKey].chapter_url) {
          var targetU = pending[bookKey].chapter_url;
          for (var i = 0; i < list.length; i++) {
            if (list[i].chapter_url === targetU) return list[i];
          }
        }
      } catch (e) {}
      list.sort(function(a, b) { return (b.accessed_at || 0) - (a.accessed_at || 0); });
      return list[0];
    });
  }

  function countAhead(startUrl, maxCount) {
    var limit = Math.max(1, maxCount || 10);
    return openDb().then(function(db) {
      if (!db || !startUrl) return { count: 0, lastCachedUrl: startUrl, nextMissingUrl: '' };
      return new Promise(function(resolve) {
        try {
          var tx = db.transaction('chapters', 'readonly');
          var store = tx.objectStore('chapters');
          var visited = {};
          var ahead = 0;
          var lastCached = startUrl;

          function step(curUrl, isFirst) {
            if (!curUrl || visited[curUrl] || ahead >= limit) {
              resolve({ count: ahead, lastCachedUrl: lastCached, nextMissingUrl: ahead >= limit ? '' : curUrl });
              return;
            }
            visited[curUrl] = true;
            var req = store.get(curUrl);
            req.onsuccess = function() {
              var rec = req.result;
              if (!rec) {
                resolve({ count: ahead, lastCachedUrl: lastCached, nextMissingUrl: curUrl });
                return;
              }
              if (!isFirst) {
                ahead++;
                lastCached = rec.chapter_url;
              }
              if (ahead >= limit || !rec.next_cached_url) {
                resolve({
                  count: ahead,
                  lastCachedUrl: lastCached,
                  nextMissingUrl: ahead >= limit ? '' : (rec.next_cached_url || '')
                });
                return;
              }
              step(rec.next_cached_url, false);
            };
            req.onerror = function() {
              resolve({ count: ahead, lastCachedUrl: lastCached, nextMissingUrl: curUrl });
            };
          }
          step(startUrl, true);
        } catch (err) {
          resolve({ count: 0, lastCachedUrl: startUrl, nextMissingUrl: '' });
        }
      });
    });
  }

  function clearLocalCache() {
    return openDb().then(function(db) {
      if (!db) return;
      return new Promise(function(resolve) {
        try {
          var tx = db.transaction('chapters', 'readwrite');
          tx.objectStore('chapters').clear();
          tx.oncomplete = function() { resolve(); };
          tx.onerror = function() { resolve(); };
        } catch (err) {
          resolve();
        }
      });
    });
  }

  function getStats() {
    return openDb().then(function(db) {
      if (!db) return { total: 0 };
      return new Promise(function(resolve) {
        try {
          var tx = db.transaction('chapters', 'readonly');
          var req = tx.objectStore('chapters').count();
          req.onsuccess = function() { resolve({ total: req.result || 0 }); };
          req.onerror = function() { resolve({ total: 0 }); };
        } catch (err) {
          resolve({ total: 0 });
        }
      });
    });
  }

  function loadPendingMap() {
    try {
      var raw = localStorage.getItem(PENDING_KEY);
      var parsed = raw ? JSON.parse(raw) : {};
      return (parsed && typeof parsed === 'object') ? parsed : {};
    } catch (e) { return {}; }
  }

  function savePendingMap(map) {
    try { localStorage.setItem(PENDING_KEY, JSON.stringify(map || {})); } catch (e) {}
  }

  function queueProgress(bookKey, chapterTitle, chapterUrl) {
    if (!bookKey || !chapterUrl) return;
    var map = loadPendingMap();
    map[bookKey] = {
      book_key: bookKey,
      chapter_title: chapterTitle || '',
      chapter_url: chapterUrl,
      ts: Date.now()
    };
    savePendingMap(map);
  }

  function flushProgressQueue() {
    var map = loadPendingMap();
    var keys = Object.keys(map);
    if (!keys.length) return Promise.resolve(0);
    if (typeof navigator !== 'undefined' && navigator.onLine === false) return Promise.resolve(0);
    var synced = 0;
    return Promise.all(keys.map(function(bk) {
      var item = map[bk];
      if (!item || !item.chapter_url) { delete map[bk]; return Promise.resolve(); }
      return fetchWithTimeout('/api/progress', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        keepalive: true,
        body: JSON.stringify({
          book_key: item.book_key,
          chapter_title: item.chapter_title,
          chapter_url: item.chapter_url
        })
      }, 4000).then(function(r) {
        if (r && (r.ok || r.status === 404 || r.status === 400)) {
          var cur = loadPendingMap();
          if (cur[bk] && cur[bk].ts === item.ts) {
            delete cur[bk];
            savePendingMap(cur);
          }
          if (r.ok) synced++;
        }
      }).catch(function() {});
    })).then(function() { return synced; });
  }

  function fetchWithTimeout(url, opts, timeoutMs) {
    if (typeof AbortController === 'undefined') {
      return fetch(url, opts);
    }
    var ctrl = new AbortController();
    var tid = setTimeout(function() { ctrl.abort(); }, timeoutMs || 3500);
    var merged = Object.assign({}, opts || {}, { signal: ctrl.signal });
    return fetch(url, merged).finally(function() { clearTimeout(tid); });
  }

  function saveBooksSnapshot(books) {
    if (!Array.isArray(books)) return;
    try { localStorage.setItem(BOOKS_SNAP_KEY, JSON.stringify({ ts: Date.now(), books: books })); } catch (e) {}
  }

  function getBooksSnapshot() {
    try {
      var raw = localStorage.getItem(BOOKS_SNAP_KEY);
      var obj = raw ? JSON.parse(raw) : null;
      return (obj && Array.isArray(obj.books)) ? obj.books : [];
    } catch (e) { return []; }
  }

  function registerSW() {
    try {
      if ('serviceWorker' in navigator && window.isSecureContext) {
        navigator.serviceWorker.register('/sw.js', { scope: '/' }).then(function(reg) {
          if (reg && reg.update) reg.update().catch(function() {});
        }).catch(function() {});
      }
    } catch (e) {}
  }

  function forceRefreshPage(fallbackUrl) {
    var done = false;
    function go() {
      if (done) return;
      done = true;
      if (fallbackUrl) {
        window.location.replace(fallbackUrl);
        return;
      }
      var sep = window.location.search ? '&' : '?';
      var base = window.location.pathname || '/';
      if (base === '/' || base === '/index.html') {
        window.location.replace('/?home=1&_r=' + Date.now());
      } else {
        var cleanQs = (window.location.search || '').replace(/([?&])_r=\d+&?/g, '$1').replace(/[?&]$/, '');
        var s = cleanQs ? (cleanQs + '&') : '?';
        window.location.replace(base + s + '_r=' + Date.now());
      }
    }
    try {
      if ('serviceWorker' in navigator && window.isSecureContext) {
        navigator.serviceWorker.getRegistration('/').then(function(reg) {
          if (reg && reg.update) {
            return Promise.race([
              reg.update().catch(function() {}),
              new Promise(function(resolve) { setTimeout(resolve, 1200); })
            ]);
          }
        }).finally(go);
        setTimeout(go, 1500);
        return;
      }
    } catch (e) {}
    go();
  }

  window.NCR_OFFLINE = {
    saveChapters: saveChapters,
    getChapter: getChapter,
    getBookChapters: getBookChapters,
    getLatestChapterForBook: getLatestChapterForBook,
    countAhead: countAhead,
    clearLocalCache: clearLocalCache,
    getStats: getStats,
    queueProgress: queueProgress,
    loadPendingMap: loadPendingMap,
    flushProgressQueue: flushProgressQueue,
    fetchWithTimeout: fetchWithTimeout,
    saveBooksSnapshot: saveBooksSnapshot,
    getBooksSnapshot: getBooksSnapshot,
    forceRefreshPage: forceRefreshPage
  };

  registerSW();
  window.addEventListener('online', function() { flushProgressQueue(); });
  setTimeout(function() { flushProgressQueue(); }, 300);
})();

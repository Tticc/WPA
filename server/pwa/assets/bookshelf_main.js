(function(){
  var store = window.NCR_OFFLINE;
  var splash = document.getElementById('ncr-boot-splash');
  var cancelBtn = document.getElementById('ncr-boot-cancel');
  var offlineBanner = document.getElementById('ncr-offline-banner');
  var bootCancelled = false;

  if (store && Array.isArray(window.__NCR_INITIAL_BOOKS__)) {
    store.saveBooksSnapshot(window.__NCR_INITIAL_BOOKS__);
  }

  function hideSplash() {
    if (splash) splash.classList.remove('show');
  }

  if (cancelBtn) {
    cancelBtn.addEventListener('click', function() {
      bootCancelled = true;
      hideSplash();
      try { localStorage.setItem('ncr_pwa_last_view_v1', JSON.stringify({ type: 'home', ts: Date.now() })); } catch (e) {}
    });
  }

  function applyLocalProgressToCards(remoteBooks) {
    var pending = store ? store.loadPendingMap() : {};
    var byKey = {};
    if (Array.isArray(remoteBooks)) {
      remoteBooks.forEach(function(b) { if (b && b.book_key) byKey[b.book_key] = b; });
    }
    document.querySelectorAll('.book-card[data-book-key]').forEach(function(card) {
      var bk = card.getAttribute('data-book-key');
      var pEl = card.querySelector('.chapter-name');
      if (!pEl) return;
      var pend = pending[bk];
      var rem = byKey[bk];
      if (pend && pend.chapter_title) {
        pEl.textContent = '读至：' + pend.chapter_title;
      } else if (rem && rem.chapter_title) {
        pEl.textContent = '读至：' + rem.chapter_title;
      }
    });
  }

  function refreshBookshelf() {
    if (!store) return;
    applyLocalProgressToCards(null);
    if (typeof navigator !== 'undefined' && navigator.onLine === false) {
      if (offlineBanner) offlineBanner.classList.add('show');
      return;
    }
    store.flushProgressQueue().then(function() {
      return store.fetchWithTimeout('/api/books', {}, 3500);
    }).then(function(r) {
      return (r && r.ok) ? r.json() : null;
    }).then(function(res) {
      if (res && res.ok && Array.isArray(res.books)) {
        if (offlineBanner) offlineBanner.classList.remove('show');
        store.saveBooksSnapshot(res.books);
        applyLocalProgressToCards(res.books);
      }
    }).catch(function() {
      if (offlineBanner) offlineBanner.classList.add('show');
    });
  }

  window.__NCR_REFRESH_BOOKSHELF__ = refreshBookshelf;

  function openBookWithFallback(bookKey, fallbackUrl) {
    if (!store) {
      window.location.href = '/read?key=' + encodeURIComponent(bookKey);
      return;
    }
    var hasSW = !!(navigator.serviceWorker && navigator.serviceWorker.controller);
    if (typeof navigator !== 'undefined' && navigator.onLine === false) {
      if (hasSW) {
        window.location.href = '/cache-shell?key=' + encodeURIComponent(bookKey) + (fallbackUrl ? '&url=' + encodeURIComponent(fallbackUrl) : '');
      } else if (window.NCR_READER) {
        window.NCR_READER.openOfflineTarget(bookKey, fallbackUrl);
      }
      return;
    }
    store.fetchWithTimeout('/api/read-target?key=' + encodeURIComponent(bookKey), {}, 2200)
      .then(function(r) { return (r && r.ok) ? r.json() : null; })
      .then(function(res) {
        if (bootCancelled) return;
        if (res && res.ok && res.url) {
          if (res.mode === 'cache') {
            window.location.href = '/cache?url=' + encodeURIComponent(res.url);
          } else {
            window.location.href = res.url;
          }
        } else {
          hideSplash();
          if (window.NCR_READER) window.NCR_READER.openOfflineTarget(bookKey, fallbackUrl);
        }
      })
      .catch(function() {
        if (bootCancelled) return;
        hideSplash();
        if (window.NCR_READER) window.NCR_READER.openOfflineTarget(bookKey, fallbackUrl);
      });
  }

  document.addEventListener('click', function(e) {
    var readBtn = e.target && e.target.closest ? e.target.closest('.js-read-btn') : null;
    if (!readBtn) return;
    var bk = readBtn.getAttribute('data-book-key');
    if (!bk) return;
    e.preventDefault();
    openBookWithFallback(bk, '');
  });

  // 冷启动恢复处理：优先 0ms 打开本地 IndexedDB 已缓存章节，后台校对服务端是否有更新进度
  var bootTarget = window.__NCR_BOOT_TARGET__;
  if (bootTarget) {
    if (bootTarget.type === 'cache') {
      var bk = bootTarget.bookKey || '';
      var lastUrl = '';
      if (bootTarget.url && bootTarget.url.indexOf('url=') >= 0) {
        lastUrl = new URLSearchParams(bootTarget.url.split('?')[1] || '').get('url') || '';
      }
      var openedLocally = false;
      var localCheck = (store && lastUrl) ? store.getChapter(lastUrl) : Promise.resolve(null);
      localCheck.then(function(localCh) {
        if (bootCancelled) return;
        if (localCh && localCh.chapter_url && window.NCR_READER) {
          openedLocally = true;
          window.NCR_READER.openOfflineTarget(bk, lastUrl);
        } else if (splash && navigator.onLine !== false) {
          splash.classList.add('show');
        }
        if (typeof navigator !== 'undefined' && navigator.onLine === false) {
          if (!openedLocally && window.NCR_READER) {
            window.NCR_READER.openOfflineTarget(bk, lastUrl);
          }
          return;
        }
        store.fetchWithTimeout('/api/read-target?key=' + encodeURIComponent(bk), {}, 2000)
          .then(function(r) { return (r && r.ok) ? r.json() : null; })
          .then(function(res) {
            if (bootCancelled) return;
            if (res && res.ok && res.mode === 'cache' && res.url) {
              if (!openedLocally) {
                window.location.replace('/cache?url=' + encodeURIComponent(res.url));
              } else if (res.url !== lastUrl && document.body.classList.contains('ncr-reader-active')) {
                window.location.replace('/cache?url=' + encodeURIComponent(res.url));
              }
            } else if (!openedLocally) {
              hideSplash();
              if (window.NCR_READER) window.NCR_READER.openOfflineTarget(bk, lastUrl);
            }
          })
          .catch(function() {
            if (bootCancelled || openedLocally) return;
            hideSplash();
            if (window.NCR_READER) window.NCR_READER.openOfflineTarget(bk, lastUrl);
          });
      });
    } else if (bootTarget.type === 'book' && bootTarget.url) {
      if (typeof navigator !== 'undefined' && navigator.onLine !== false) {
        if (splash) splash.classList.add('show');
        store.fetchWithTimeout('/api/book?key=' + encodeURIComponent(bootTarget.bookKey || '') + '&lite=1', {}, 2000)
          .then(function(r) {
            if (bootCancelled) return;
            if (r && r.ok) {
              window.location.replace(bootTarget.url);
            } else {
              hideSplash();
              if (offlineBanner) offlineBanner.classList.add('show');
            }
          })
          .catch(function() {
            hideSplash();
            if (offlineBanner) offlineBanner.classList.add('show');
          });
      } else if (offlineBanner) {
        offlineBanner.classList.add('show');
      }
    }
  }

  refreshBookshelf();
  window.addEventListener('pageshow', function(e) {
    if (e.persisted) refreshBookshelf();
  });
  window.addEventListener('online', function() { refreshBookshelf(); });

  // Web Push 最小原型控制器（独立绑定，避免前置逻辑异常影响；SW 获取带超时防卡死）
  (function initPushTester() {
    var toggleBtn = document.getElementById('ncr-push-toggle');
    var panel = document.getElementById('ncr-push-panel');
    var statusEl = document.getElementById('ncr-push-status');
    var hintEl = document.getElementById('ncr-push-hint');
    var subBtn = document.getElementById('ncr-push-sub-btn');
    var testBtn = document.getElementById('ncr-push-test-btn');
    var unsubBtn = document.getElementById('ncr-push-unsub-btn');
    var titleInput = document.getElementById('ncr-push-title');
    var bodyInput = document.getElementById('ncr-push-body');
    var logEl = document.getElementById('ncr-push-log');
    if (!toggleBtn || !panel) return;

    var pushState = { supported: false, publicKey: '', subCount: 0, currentEndpoint: '' };

    function showLog(msg) {
      if (!logEl) return;
      if (!msg) {
        logEl.classList.remove('show');
        logEl.textContent = '';
        return;
      }
      logEl.textContent = msg;
      logEl.classList.add('show');
    }

    function urlBase64ToUint8Array(base64String) {
      var padding = '='.repeat((4 - (base64String.length % 4)) % 4);
      var base64 = (base64String + padding).replace(/-/g, '+').replace(/_/g, '/');
      var rawData = window.atob(base64);
      var outputArray = new Uint8Array(rawData.length);
      for (var i = 0; i < rawData.length; ++i) {
        outputArray[i] = rawData.charCodeAt(i);
      }
      return outputArray;
    }

    function isStandaloneMode() {
      return window.navigator.standalone === true ||
        (window.matchMedia && window.matchMedia('(display-mode: standalone)').matches);
    }

    function getSwRegWithTimeout(ms) {
      if (!('serviceWorker' in navigator) || !window.isSecureContext) {
        return Promise.resolve(null);
      }
      return navigator.serviceWorker.getRegistration('/').then(function(reg) {
        if (!reg) {
          return navigator.serviceWorker.register('/sw.js', { scope: '/' });
        }
        return reg;
      }).then(function(reg) {
        if (!reg) return null;
        if (reg.active) return reg;
        return Promise.race([
          navigator.serviceWorker.ready,
          new Promise(function(resolve) { setTimeout(function() { resolve(reg); }, ms || 3000); })
        ]);
      }).catch(function() { return null; });
    }

    async function refreshPushStatus() {
      try {
        var r = await fetch('/api/push/status', { cache: 'no-store' });
        var data = await r.json();
        if (data && data.ok) {
          pushState.supported = !!data.supported;
          pushState.publicKey = data.public_key || '';
          pushState.subCount = Number(data.subscription_count || 0);
        }
      } catch (e) {}

      var hasPush = 'PushManager' in window && 'Notification' in window;
      var perm = ('Notification' in window) ? Notification.permission : 'unsupported';
      var standalone = isStandaloneMode();
      var localSub = null;
      if (hasPush && window.isSecureContext) {
        try {
          var reg = await getSwRegWithTimeout(2500);
          if (reg && reg.pushManager) {
            localSub = await reg.pushManager.getSubscription();
            pushState.currentEndpoint = localSub ? localSub.endpoint : '';
          }
        } catch (e) {}
      }

      if (hintEl) {
        if (!window.isSecureContext) {
          hintEl.textContent = '当前不是 HTTPS 安全上下文，无法启用 Service Worker 与推送，请通过 tailscale serve HTTPS 域名访问。';
          hintEl.classList.add('show');
        } else if (!hasPush && /iPhone|iPad|iPod/i.test(navigator.userAgent || '') && !standalone) {
          hintEl.textContent = '检测到 iOS 浏览器标签页模式：请先点 Safari 底部「分享 → 添加到主屏幕」，再从桌面图标打开即可开启 Web Push。';
          hintEl.classList.add('show');
        } else if (perm === 'denied') {
          hintEl.textContent = '通知权限已被系统拒绝，请前往 iPhone「设置 → 通知」中重新允许本应用发送通知。';
          hintEl.classList.add('show');
        } else {
          hintEl.classList.remove('show');
        }
      }

      if (statusEl) {
        var lines = [
          '服务端 Web Push：' + (pushState.supported ? '已就绪' : '未安装 pywebpush') + ' · 已订阅设备：' + pushState.subCount,
          '本机状态：' + (localSub ? '已订阅' : '未订阅') + ' · 权限：' + perm + (standalone ? ' · PWA 独立模式' : '')
        ];
        statusEl.textContent = lines.join(' ｜ ');
      }
      toggleBtn.textContent = localSub ? '推送测试 ✓' : '推送测试';
    }

    window.__NCR_REFRESH_PUSH__ = refreshPushStatus;

    if (subBtn) {
      subBtn.addEventListener('click', async function() {
        showLog('正在请求通知权限并注册推送...');
        if (!('Notification' in window) || !('PushManager' in window) || !('serviceWorker' in navigator)) {
          showLog('当前环境不支持 Web Push（iPhone 需 iOS 16.4+ 且从主屏幕 PWA 图标打开）。');
          return;
        }
        if (!pushState.publicKey) {
          try {
            var sr = await fetch('/api/push/status', { cache: 'no-store' });
            var sd = await sr.json();
            if (sd && sd.public_key) pushState.publicKey = sd.public_key;
          } catch (e) {}
          if (!pushState.publicKey) {
            showLog('未获取到服务端 VAPID 公钥，请检查网络与服务端状态。');
            refreshPushStatus();
            return;
          }
        }
        try {
          var perm = Notification.permission;
          if (perm === 'default') {
            perm = await Notification.requestPermission();
          }
          if (perm !== 'granted') {
            showLog('未获得通知权限：' + perm);
            refreshPushStatus();
            return;
          }
          var reg = await getSwRegWithTimeout(4000);
          if (!reg || !reg.pushManager) {
            showLog('Service Worker 尚未就绪，请下拉刷新页面后再试。');
            return;
          }
          if (reg.update) {
            try { await reg.update(); } catch (e) {}
          }
          var sub = await reg.pushManager.getSubscription();
          if (!sub) {
            sub = await reg.pushManager.subscribe({
              userVisibleOnly: true,
              applicationServerKey: urlBase64ToUint8Array(pushState.publicKey)
            });
          }
          var subJson = sub.toJSON ? sub.toJSON() : JSON.parse(JSON.stringify(sub));
          var resp = await fetch('/api/push/subscribe', {
            method: 'POST',
            headers: { 'Content-Type': 'application/json' },
            body: JSON.stringify({ subscription: subJson })
          });
          var res = await resp.json();
          if (res && res.ok) {
            showLog('订阅成功！当前服务端共有 ' + res.subscription_count + ' 个已订阅设备。现在可以点「发送测试通知」或锁屏后测试。');
          } else {
            showLog('保存订阅失败：' + JSON.stringify(res));
          }
        } catch (err) {
          showLog('订阅异常：' + (err && err.message ? err.message : String(err)));
        }
        refreshPushStatus();
      });
    }

    if (testBtn) {
      testBtn.addEventListener('click', async function() {
        showLog('正在通过 APNs / Push 网关发送测试通知...');
        try {
          var resp = await fetch('/api/push/test', {
            method: 'POST',
            headers: { 'Content-Type': 'application/json' },
            body: JSON.stringify({
              title: (titleInput && titleInput.value) ? titleInput.value : 'WPA 测试通知',
              body: (bodyInput && bodyInput.value) ? bodyInput.value : 'Web Push 通道正常！',
              url: '/'
            })
          });
          var res = await resp.json();
          if (res && res.ok) {
            showLog('发送成功：送达 ' + res.sent + ' / ' + res.total + ' 台设备。详情：' + JSON.stringify(res.details || []));
          } else {
            showLog('发送未成功：' + JSON.stringify(res));
          }
        } catch (err) {
          showLog('请求失败：' + (err && err.message ? err.message : String(err)));
        }
        refreshPushStatus();
      });
    }

    if (unsubBtn) {
      unsubBtn.addEventListener('click', async function() {
        showLog('正在取消订阅...');
        try {
          var ep = pushState.currentEndpoint;
          var reg = await getSwRegWithTimeout(2500);
          var sub = reg && reg.pushManager ? await reg.pushManager.getSubscription() : null;
          if (sub) {
            ep = sub.endpoint || ep;
            await sub.unsubscribe();
          }
          if (ep) {
            await fetch('/api/push/unsubscribe', {
              method: 'POST',
              headers: { 'Content-Type': 'application/json' },
              body: JSON.stringify({ endpoint: ep })
            });
          }
          showLog('已取消本机订阅。');
        } catch (err) {
          showLog('取消订阅失败：' + (err && err.message ? err.message : String(err)));
        }
        refreshPushStatus();
      });
    }

    refreshPushStatus();
  })();
})();

(function(){
        var btn = document.getElementById('ncr-push-toggle');
        var panel = document.getElementById('ncr-push-panel');
        var closeBtn = document.getElementById('ncr-push-close');
        if (btn && panel) {
          btn.addEventListener('click', function(e) {
            e.preventDefault();
            panel.classList.toggle('show');
            if (panel.classList.contains('show') && typeof window.__NCR_REFRESH_PUSH__ === 'function') {
              window.__NCR_REFRESH_PUSH__();
            }
          });
        }
        if (closeBtn && panel) {
          closeBtn.addEventListener('click', function(e) {
            e.preventDefault();
            panel.classList.remove('show');
          });
        }
        var refreshBtn = document.getElementById('ncr-refresh-btn');
        if (refreshBtn) {
          refreshBtn.addEventListener('click', function(e) {
            e.preventDefault();
            refreshBtn.disabled = true;
            refreshBtn.textContent = '...';
            if (window.NCR_OFFLINE && window.NCR_OFFLINE.forceRefreshPage) {
              window.NCR_OFFLINE.forceRefreshPage();
            } else {
              window.location.replace('/?home=1&_r=' + Date.now());
            }
          });
        }
        var ptrEl = document.getElementById('ncr-ptr');
        if (ptrEl) {
          var ptrArmed = false, ptrReady = false, ptrStartY = 0, ptrStartX = 0;
          document.addEventListener('touchstart', function(e) {
            if (document.body.classList.contains('ncr-reader-active')) return;
            if (!e.touches || e.touches.length !== 1) return;
            if ((window.scrollY || document.documentElement.scrollTop || 0) <= 2) {
              ptrArmed = true;
              ptrReady = false;
              ptrStartY = e.touches[0].clientY;
              ptrStartX = e.touches[0].clientX;
            } else {
              ptrArmed = false;
            }
          }, { passive: true });
          document.addEventListener('touchmove', function(e) {
            if (!ptrArmed || !e.touches || e.touches.length !== 1) return;
            var dy = e.touches[0].clientY - ptrStartY;
            var dx = Math.abs(e.touches[0].clientX - ptrStartX);
            if (dy <= 6 || dx > dy) {
              if (dy < 0) ptrArmed = false;
              return;
            }
            var h = Math.min(60, Math.round(dy * 0.45));
            ptrEl.classList.add('dragging');
            ptrEl.style.height = h + 'px';
            ptrEl.style.opacity = String(Math.min(1, h / 36));
            ptrReady = h >= 44;
            ptrEl.classList.toggle('ready', ptrReady);
            ptrEl.textContent = ptrReady ? '↑ 松手刷新书架' : '↓ 下拉刷新';
          }, { passive: true });
          document.addEventListener('touchend', function() {
            if (!ptrArmed) return;
            ptrArmed = false;
            ptrEl.classList.remove('dragging');
            if (ptrReady) {
              ptrReady = false;
              ptrEl.style.height = '44px';
              ptrEl.style.opacity = '1';
              ptrEl.textContent = '正在刷新...';
              if (navigator.onLine === false) {
                ptrEl.textContent = '当前离线，已显示本地缓存';
                setTimeout(function() { ptrEl.style.height = '0'; ptrEl.style.opacity = '0'; }, 1200);
                return;
              }
              if (window.NCR_OFFLINE && window.NCR_OFFLINE.forceRefreshPage) {
                window.NCR_OFFLINE.forceRefreshPage();
              } else {
                window.location.replace('/?home=1&_r=' + Date.now());
              }
            } else {
              ptrEl.style.height = '0';
              ptrEl.style.opacity = '0';
            }
          }, { passive: true });
        }
      })();

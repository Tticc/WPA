(function(){
  var LAST_KEY = 'ncr_pwa_last_view_v1';
  var SESS_KEY = 'ncr_pwa_session_v1';
  try { sessionStorage.setItem(SESS_KEY, '1'); } catch (e) {}
  window.addEventListener('pageshow', function(e){
    if (e.persisted && window.NCR_OFFLINE) {
      window.NCR_OFFLINE.flushProgressQueue();
    }
  });
  var isStandalone = window.navigator.standalone === true ||
    (window.matchMedia && window.matchMedia('(display-mode: standalone)').matches);
  document.addEventListener('click', function(e){
    var a = e.target && e.target.closest ? e.target.closest('a[href]') : null;
    if (!a) return;
    if (a.getAttribute('data-go-home') === '1') {
      try { localStorage.setItem(LAST_KEY, JSON.stringify({type: 'home', ts: Date.now()})); } catch (err) {}
    }
    if (!isStandalone) return;
    if (e.defaultPrevented || e.metaKey || e.ctrlKey || e.shiftKey || e.altKey) return;
    if (a.getAttribute('data-pwa-external') === '1') {
      e.preventDefault();
      window.open(a.href, '_blank', 'noopener,noreferrer');
      return;
    }
    if (a.target === '_blank' || a.hasAttribute('download') || a.getAttribute('data-no-pwa-intercept') === '1') return;
    var href = a.getAttribute('href') || '';
    if (!href || href.charAt(0) === '#' || href.indexOf('javascript:') === 0) return;
    try {
      var u = new URL(a.href, window.location.href);
      if (u.origin === window.location.origin && u.pathname !== '/script' && u.pathname !== '/wpa-reader.user.js') {
        e.preventDefault();
        window.location.href = u.href;
      }
    } catch (err) {}
  });
})();

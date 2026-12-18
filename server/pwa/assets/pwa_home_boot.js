(function(){
  var LAST_KEY = 'ncr_pwa_last_view_v1';
  var SESS_KEY = 'ncr_pwa_session_v1';
  function isStandalone(){
    return window.navigator.standalone === true ||
      (window.matchMedia && window.matchMedia('(display-mode: standalone)').matches);
  }
  window.__NCR_BOOT_TARGET__ = null;
  try {
    var params = new URLSearchParams(window.location.search || '');
    var forcedHome = params.get('home') === '1';
    if (forcedHome) {
      sessionStorage.setItem(SESS_KEY, '1');
      localStorage.setItem(LAST_KEY, JSON.stringify({type: 'home', ts: Date.now()}));
      if (window.history && window.history.replaceState) {
        window.history.replaceState(null, '', '/');
      }
      return;
    }
    var hasSearch = !!(window.location.search && window.location.search.length > 1);
    var alreadyBooted = sessionStorage.getItem(SESS_KEY) === '1';
    sessionStorage.setItem(SESS_KEY, '1');
    if (isStandalone() && !alreadyBooted && !hasSearch) {
      var raw = localStorage.getItem(LAST_KEY);
      if (raw) {
        var last = JSON.parse(raw);
        if (last && (last.type === 'cache' || last.type === 'book')) {
          window.__NCR_BOOT_TARGET__ = last;
          return;
        }
      }
    }
    if (!hasSearch) {
      localStorage.setItem(LAST_KEY, JSON.stringify({type: 'home', ts: Date.now()}));
    }
  } catch (e) {}
})();

(function(){
  var THEMES = { paper: '#f6f1e7', green: '#cce8cf', light: '#ffffff', oled: '#000000' };
  try {
    var raw = localStorage.getItem('ncr_offline_settings_v1');
    var s = raw ? JSON.parse(raw) : {};
    var theme = s.theme;
    if (!theme || !THEMES[theme]) {
      theme = (window.matchMedia && window.matchMedia('(prefers-color-scheme: dark)').matches) ? 'oled' : 'paper';
    }
    document.documentElement.setAttribute('data-reader-theme', theme);
    window.__NCR_READER_THEME_COLOR__ = THEMES[theme];
  } catch (e) {}
})();

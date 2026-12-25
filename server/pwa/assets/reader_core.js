(function(){
  var LAST_KEY = 'ncr_pwa_last_view_v1';
  var SESS_KEY = 'ncr_pwa_session_v1';
  var SETTINGS_KEY = 'ncr_offline_settings_v1';
  var SCROLL_KEY = 'ncr_offline_scroll_v1';

  var THEME_COLORS = { paper: '#f6f1e7', green: '#cce8cf', light: '#ffffff', oled: '#000000' };
  var FONTS = {
    sans: '-apple-system, BlinkMacSystemFont, "PingFang SC", "Hiragino Sans GB", "Microsoft YaHei", sans-serif',
    serif: '"Songti SC", "Noto Serif CJK SC", "Source Han Serif SC", "SimSun", Georgia, serif',
    kai: '"Kaiti SC", "STKaiti", "KaiTi", "BiauKai", serif'
  };

  var state = window.__NCR_INITIAL_CHAPTER__ || { is_shell: true };
  var embeddedMode = !!window.__NCR_EMBEDDED_READER__;
  var prefetchCache = new Map();
  var prefetchRunId = 0;
  var loadingChapter = false;
  var barsVisible = false;
  var sheetVisible = false;
  var toastTimer = null;
  var scrollSaveTimer = null;

  var elHomeBtn = document.getElementById('r-home-btn');
  var elTopbar = document.getElementById('r-topbar');
  var elBottombar = document.getElementById('r-bottombar');
  var elSheet = document.getElementById('r-sheet');
  var elTopTitle = document.getElementById('r-topbar-title');
  var elOriginLink = document.getElementById('r-origin-link');
  var elBookName = document.getElementById('r-book-name');
  var elCacheBadge = document.getElementById('r-cache-badge');
  var elTitle = document.getElementById('r-title');
  var elContent = document.getElementById('r-content');
  var elTailSpacer = document.getElementById('r-tail-spacer');
  var elFootPrev = document.getElementById('r-foot-prev');
  var elFootToc = document.getElementById('r-foot-toc');
  var elFootNext = document.getElementById('r-foot-next');
  var elBarPrev = document.getElementById('r-bar-prev');
  var elBarToc = document.getElementById('r-bar-toc');
  var elBarTts = document.getElementById('r-bar-tts');
  var elBarNext = document.getElementById('r-bar-next');
  var elTtsDock = document.getElementById('r-tts-dock');
  var elTtsToggle = document.getElementById('r-tts-toggle');
  var elTtsRateQuick = document.getElementById('r-tts-rate-quick');
  var elTtsSleepPill = document.getElementById('r-tts-sleep-pill');
  var elTtsVoiceSelect = document.getElementById('r-tts-voice');
  var elLocalStat = document.getElementById('r-local-stat');
  var elToast = document.getElementById('r-toast');

  var ttsState = 'idle'; // idle | playing | paused
  var ttsQueue = [];
  var ttsChunkIdx = 0;
  var ttsSessionId = 0;
  var ttsPendingAuto = false;
  var ttsHighlightEl = null;
  var ttsCurrentUtterance = null;
  var ttsSleepMode = '0'; // '0' | 'chapter' | '15' | '30' | '60'
  var ttsSleepEndAt = 0;
  var ttsSleepTimer = null;
  var wakeLockSentinel = null;
  var TTS_QUICK_RATES = [1.0, 1.2, 1.5, 1.8, 2.0, 0.8];

  function isReaderActive() {
    return document.body.classList.contains('ncr-reader-active');
  }

  function loadSettings() {
    var defTheme = (window.matchMedia && window.matchMedia('(prefers-color-scheme: dark)').matches) ? 'oled' : 'paper';
    var base = { theme: defTheme, fontSize: 19, fontFamily: 'sans', tapToPage: true, prefetchCount: 10, ttsRate: 1.0, ttsVoice: '' };
    try {
      var raw = localStorage.getItem(SETTINGS_KEY);
      if (raw) {
        var parsed = JSON.parse(raw);
        if (parsed && typeof parsed === 'object') {
          if (THEME_COLORS[parsed.theme]) base.theme = parsed.theme;
          if (typeof parsed.fontSize === 'number') base.fontSize = Math.max(15, Math.min(28, Math.round(parsed.fontSize)));
          if (FONTS[parsed.fontFamily]) base.fontFamily = parsed.fontFamily;
          if (typeof parsed.tapToPage === 'boolean') base.tapToPage = parsed.tapToPage;
          if (typeof parsed.prefetchCount === 'number' && [5, 10, 20, 30].indexOf(parsed.prefetchCount) >= 0) {
            base.prefetchCount = parsed.prefetchCount;
          }
          if (typeof parsed.ttsRate === 'number' && isFinite(parsed.ttsRate)) {
            base.ttsRate = Math.max(0.7, Math.min(2.2, Math.round(parsed.ttsRate * 10) / 10));
          }
          if (typeof parsed.ttsVoice === 'string') {
            base.ttsVoice = parsed.ttsVoice;
          }
        }
      }
    } catch (e) {}
    return base;
  }

  var settings = loadSettings();

  function saveSettings() {
    try { localStorage.setItem(SETTINGS_KEY, JSON.stringify(settings)); } catch (e) {}
  }

  function applySettings() {
    document.documentElement.setAttribute('data-reader-theme', settings.theme);
    document.documentElement.style.setProperty('--reader-fs', settings.fontSize + 'px');
    document.documentElement.style.setProperty('--reader-font', FONTS[settings.fontFamily] || FONTS.sans);
    if (isReaderActive()) {
      var meta = document.getElementById('ncr-theme-color');
      if (meta && THEME_COLORS[settings.theme]) meta.setAttribute('content', THEME_COLORS[settings.theme]);
    }
    var fsVal = document.getElementById('r-fs-val');
    if (fsVal) fsVal.textContent = settings.fontSize + 'px';
    var tapBtn = document.getElementById('r-tap-toggle');
    if (tapBtn) {
      tapBtn.textContent = settings.tapToPage ? '已开启' : '已关闭';
      tapBtn.classList.toggle('active', !!settings.tapToPage);
    }
    document.querySelectorAll('[data-set-theme]').forEach(function(b) {
      b.classList.toggle('active', b.getAttribute('data-set-theme') === settings.theme);
    });
    document.querySelectorAll('[data-set-font]').forEach(function(b) {
      b.classList.toggle('active', b.getAttribute('data-set-font') === settings.fontFamily);
    });
    document.querySelectorAll('[data-set-prefetch]').forEach(function(b) {
      b.classList.toggle('active', Number(b.getAttribute('data-set-prefetch')) === settings.prefetchCount);
    });
    var rateText = (settings.ttsRate || 1.0).toFixed(1) + 'x';
    var rateVal = document.getElementById('r-tts-rate-val');
    if (rateVal) rateVal.textContent = rateText;
    if (elTtsRateQuick) elTtsRateQuick.textContent = rateText;
    if (elTtsVoiceSelect && elTtsVoiceSelect.value !== (settings.ttsVoice || '')) {
      var hasOpt = false;
      for (var vi = 0; vi < elTtsVoiceSelect.options.length; vi++) {
        if (elTtsVoiceSelect.options[vi].value === (settings.ttsVoice || '')) {
          hasOpt = true;
          break;
        }
      }
      if (hasOpt) elTtsVoiceSelect.value = settings.ttsVoice || '';
    }
    document.querySelectorAll('[data-set-sleep]').forEach(function(b) {
      b.classList.toggle('active', b.getAttribute('data-set-sleep') === ttsSleepMode);
    });
  }

  function ttsSupported() {
    return typeof window !== 'undefined' && 'speechSynthesis' in window && typeof window.SpeechSynthesisUtterance === 'function';
  }

  function ttsCleanText(raw) {
    var s = String(raw || '')
      .replace(/[\u200b-\u200f\ufeff]/g, '')
      .replace(/\u3000/g, ' ')
      .replace(/[=_\-*~—─━·•◆★☆■□]{3,}/g, ' ')
      .replace(/\s+/g, ' ')
      .trim();
    if (!s || !/[\u4e00-\u9fffA-Za-z0-9]/.test(s)) return '';
    return s;
  }

  function ttsSplitText(raw, maxLen) {
    var limit = maxLen || 140;
    var cleaned = ttsCleanText(raw);
    if (!cleaned) return [];
    if (cleaned.length <= limit) return [cleaned];
    var parts = cleaned.match(/[^。！？；.!?;…]+[。！？；.!?;…]*/g) || [cleaned];
    var out = [];
    var buf = '';
    function pushPiece(piece) {
      if (piece.length <= limit + 20) {
        if (buf && (buf.length + piece.length) > limit) {
          out.push(buf.trim());
          buf = piece;
        } else {
          buf += piece;
        }
        return;
      }
      if (buf) {
        out.push(buf.trim());
        buf = '';
      }
      var subs = piece.match(/[^，、,：:]+[，、,：:]*/g) || [piece];
      var subBuf = '';
      for (var si = 0; si < subs.length; si++) {
        var sub = subs[si];
        if (sub.length > limit) {
          if (subBuf) { out.push(subBuf.trim()); subBuf = ''; }
          for (var k = 0; k < sub.length; k += limit) {
            out.push(sub.slice(k, k + limit).trim());
          }
        } else if (subBuf && (subBuf.length + sub.length) > limit) {
          out.push(subBuf.trim());
          subBuf = sub;
        } else {
          subBuf += sub;
        }
      }
      if (subBuf.trim()) out.push(subBuf.trim());
    }
    for (var pi = 0; pi < parts.length; pi++) {
      pushPiece(parts[pi]);
    }
    if (buf.trim()) out.push(buf.trim());
    return out.filter(function(x) { return !!x; });
  }

  function getChineseVoices() {
    if (!ttsSupported()) return [];
    var all = [];
    try { all = window.speechSynthesis.getVoices() || []; } catch (e) { all = []; }
    var zh = all.filter(function(v) {
      var lang = String(v.lang || '').toLowerCase();
      var name = String(v.name || '');
      return lang.indexOf('zh') === 0 || /chinese|中文|普通话|粤语|tingting|meijia|sinji/i.test(name);
    });
    zh.sort(function(a, b) {
      var al = String(a.lang || '').toLowerCase().replace('_', '-');
      var bl = String(b.lang || '').toLowerCase().replace('_', '-');
      var aCn = al === 'zh-cn' ? 0 : 1;
      var bCn = bl === 'zh-cn' ? 0 : 1;
      if (aCn !== bCn) return aCn - bCn;
      var aLoc = a.localService ? 0 : 1;
      var bLoc = b.localService ? 0 : 1;
      if (aLoc !== bLoc) return aLoc - bLoc;
      return String(a.name || '').localeCompare(String(b.name || ''));
    });
    return zh;
  }

  function populateTtsVoices() {
    if (!elTtsVoiceSelect) return;
    var voices = getChineseVoices();
    elTtsVoiceSelect.innerHTML = '';
    var defOpt = document.createElement('option');
    defOpt.value = '';
    defOpt.textContent = voices.length ? '跟随系统中文（自动）' : '跟随系统默认';
    elTtsVoiceSelect.appendChild(defOpt);
    voices.forEach(function(v) {
      var opt = document.createElement('option');
      opt.value = v.voiceURI || v.name || '';
      var langTag = String(v.lang || '').replace('_', '-');
      opt.textContent = (v.name || opt.value) + (langTag ? (' (' + langTag + ')') : '');
      elTtsVoiceSelect.appendChild(opt);
    });
    if (settings.ttsVoice) {
      elTtsVoiceSelect.value = settings.ttsVoice;
      if (elTtsVoiceSelect.value !== settings.ttsVoice) {
        elTtsVoiceSelect.value = '';
      }
    }
  }

  function pickTtsVoice() {
    var voices = getChineseVoices();
    if (!voices.length) return null;
    if (settings.ttsVoice) {
      for (var i = 0; i < voices.length; i++) {
        if (voices[i].voiceURI === settings.ttsVoice || voices[i].name === settings.ttsVoice) {
          return voices[i];
        }
      }
    }
    return voices[0];
  }

  function acquireWakeLock() {
    if (typeof navigator === 'undefined' || !navigator.wakeLock || !navigator.wakeLock.request) return;
    if (wakeLockSentinel) return;
    try {
      navigator.wakeLock.request('screen').then(function(sentinel) {
        if (ttsState !== 'playing') {
          try { sentinel.release(); } catch (e) {}
          return;
        }
        wakeLockSentinel = sentinel;
        sentinel.addEventListener('release', function() {
          if (wakeLockSentinel === sentinel) wakeLockSentinel = null;
        });
      }).catch(function() {});
    } catch (e) {}
  }

  function releaseWakeLock() {
    if (!wakeLockSentinel) return;
    var s = wakeLockSentinel;
    wakeLockSentinel = null;
    try { s.release().catch(function() {}); } catch (e) {}
  }

  function setTtsHighlight(el, shouldScroll) {
    var prevEl = ttsHighlightEl;
    if (prevEl && prevEl !== el) {
      prevEl.classList.remove('tts-speaking');
    }
    ttsHighlightEl = el || null;
    if (ttsHighlightEl) {
      ttsHighlightEl.classList.add('tts-speaking');
      if (shouldScroll && ttsHighlightEl !== prevEl && typeof ttsHighlightEl.scrollIntoView === 'function') {
        try {
          ttsHighlightEl.scrollIntoView({ behavior: 'smooth', block: 'center' });
        } catch (e) {
          ttsHighlightEl.scrollIntoView(true);
        }
      }
    }
  }

  function updateSleepUi() {
    document.querySelectorAll('[data-set-sleep]').forEach(function(b) {
      b.classList.toggle('active', b.getAttribute('data-set-sleep') === ttsSleepMode);
    });
    if (!elTtsSleepPill) return;
    if (ttsSleepMode === 'chapter') {
      elTtsSleepPill.textContent = '本章末停';
      elTtsSleepPill.classList.add('show');
    } else if (ttsSleepEndAt > 0) {
      var remMin = Math.max(1, Math.ceil((ttsSleepEndAt - Date.now()) / 60000));
      elTtsSleepPill.textContent = remMin + '分后停';
      elTtsSleepPill.classList.add('show');
    } else {
      elTtsSleepPill.textContent = '';
      elTtsSleepPill.classList.remove('show');
    }
  }

  function setSleepTimer(mode) {
    ttsSleepMode = String(mode || '0');
    ttsSleepEndAt = 0;
    if (ttsSleepTimer) {
      clearInterval(ttsSleepTimer);
      ttsSleepTimer = null;
    }
    if (ttsSleepMode === '15' || ttsSleepMode === '30' || ttsSleepMode === '60') {
      var mins = Number(ttsSleepMode);
      ttsSleepEndAt = Date.now() + mins * 60000;
      ttsSleepTimer = setInterval(function() {
        if (ttsState === 'idle') {
          updateSleepUi();
          return;
        }
        if (ttsSleepEndAt > 0 && Date.now() >= ttsSleepEndAt) {
          setSleepTimer('0');
          stopTts('定时时间到，已停止听书');
          return;
        }
        updateSleepUi();
      }, 15000);
    }
    updateSleepUi();
  }

  function updateTtsUi() {
    var active = ttsState !== 'idle';
    if (elBarTts) {
      elBarTts.classList.toggle('active', active);
      elBarTts.textContent = ttsState === 'playing' ? '听书中' : (ttsState === 'paused' ? '已暂停' : '听书');
    }
    if (elTtsDock) {
      elTtsDock.classList.toggle('visible', active);
      elTtsDock.classList.toggle('lifted', active && barsVisible);
      elTtsDock.classList.toggle('hidden-by-sheet', active && sheetVisible);
      elTtsDock.setAttribute('aria-hidden', (active && !sheetVisible) ? 'false' : 'true');
    }
    if (elTtsToggle) {
      elTtsToggle.textContent = ttsState === 'playing' ? '暂停' : '继续';
    }
    var rateText = (settings.ttsRate || 1.0).toFixed(1) + 'x';
    if (elTtsRateQuick) elTtsRateQuick.textContent = rateText;
    updateSleepUi();
  }

  function buildTtsQueue() {
    var queue = [];
    var titleClean = elTitle ? ttsCleanText(elTitle.textContent) : '';
    if (titleClean) {
      ttsSplitText(titleClean, 140).forEach(function(t) {
        queue.push({ text: t, el: elTitle, paraIdx: 0 });
      });
    }
    var paras = elContent ? elContent.querySelectorAll('p') : [];
    for (var i = 0; i < paras.length; i++) {
      var pEl = paras[i];
      var pClean = ttsCleanText(pEl.textContent);
      if (!pClean) continue;
      if (i === 0 && titleClean && pClean === titleClean) continue;
      var chunks = ttsSplitText(pClean, 140);
      for (var c = 0; c < chunks.length; c++) {
        queue.push({ text: chunks[c], el: pEl, paraIdx: i + 1 });
      }
    }
    return queue;
  }

  function findFirstVisibleParaIdx() {
    if ((window.scrollY || 0) < 40) return 0;
    var paras = elContent ? elContent.querySelectorAll('p') : [];
    for (var i = 0; i < paras.length; i++) {
      var rect = paras[i].getBoundingClientRect();
      if (rect.bottom > 48 && rect.height > 0) {
        return i + 1;
      }
    }
    return 0;
  }

  function findChunkIdxForPara(queue, paraIdx) {
    for (var i = 0; i < queue.length; i++) {
      if (queue[i].paraIdx >= paraIdx) return i;
    }
    return 0;
  }

  function stopTts(toastMsg) {
    ttsSessionId++;
    ttsState = 'idle';
    ttsPendingAuto = false;
    ttsQueue = [];
    ttsChunkIdx = 0;
    ttsCurrentUtterance = null;
    if (ttsSupported()) {
      try { window.speechSynthesis.cancel(); } catch (e) {}
    }
    setTtsHighlight(null, false);
    releaseWakeLock();
    updateTtsUi();
    if (toastMsg) showToast(toastMsg);
  }

  function pauseTts() {
    if (ttsState !== 'playing') return;
    ttsSessionId++;
    ttsState = 'paused';
    ttsPendingAuto = false;
    ttsCurrentUtterance = null;
    if (ttsSupported()) {
      try { window.speechSynthesis.cancel(); } catch (e) {}
    }
    releaseWakeLock();
    updateTtsUi();
  }

  function speakCurrentChunk(needCancel) {
    if (!ttsSupported()) {
      stopTts('当前浏览器不支持语音朗读');
      return;
    }
    if (ttsSleepEndAt > 0 && Date.now() >= ttsSleepEndAt) {
      setSleepTimer('0');
      stopTts('定时时间到，已停止听书');
      return;
    }
    if (!ttsQueue.length) {
      stopTts('当前章节暂无可朗读正文');
      return;
    }
    if (ttsChunkIdx >= ttsQueue.length) {
      if (ttsSleepMode === 'chapter') {
        setSleepTimer('0');
        stopTts('本章朗读完毕，已定时停止');
        return;
      }
      if (state && !state.is_shell && state.next_cached_url) {
        ttsPendingAuto = true;
        switchChapter('next');
        return;
      }
      stopTts('已朗读至缓存末章');
      return;
    }
    var item = ttsQueue[ttsChunkIdx];
    var mySession = ++ttsSessionId;
    if (needCancel !== false) {
      try { window.speechSynthesis.cancel(); } catch (e) {}
    }
    var u = new window.SpeechSynthesisUtterance(item.text);
    var voice = pickTtsVoice();
    if (voice) u.voice = voice;
    u.lang = (voice && voice.lang) ? voice.lang : 'zh-CN';
    u.rate = settings.ttsRate || 1.0;
    u.pitch = 1.0;
    ttsCurrentUtterance = u;
    ttsState = 'playing';
    setTtsHighlight(item.el, true);
    updateTtsUi();
    acquireWakeLock();

    u.onend = function() {
      if (mySession !== ttsSessionId || ttsState !== 'playing') return;
      ttsCurrentUtterance = null;
      ttsChunkIdx++;
      speakCurrentChunk(false);
    };
    u.onerror = function(ev) {
      if (mySession !== ttsSessionId) return;
      var code = ev && ev.error ? String(ev.error) : '';
      if (code === 'canceled' || code === 'interrupted') return;
      ttsState = 'paused';
      ttsCurrentUtterance = null;
      releaseWakeLock();
      updateTtsUi();
      showToast('朗读中断，可点继续重试');
    };
    try {
      window.speechSynthesis.speak(u);
    } catch (e) {
      ttsState = 'paused';
      ttsCurrentUtterance = null;
      releaseWakeLock();
      updateTtsUi();
      showToast('启动朗读失败，请重试');
    }
  }

  function startTtsFrom(paraIdx) {
    if (!ttsSupported()) {
      showToast('当前浏览器不支持语音朗读');
      return;
    }
    if (!state || state.is_shell) {
      showToast('暂无可朗读章节');
      return;
    }
    populateTtsVoices();
    ttsQueue = buildTtsQueue();
    if (!ttsQueue.length) {
      showToast('当前章节暂无可朗读正文');
      return;
    }
    var startPara = (typeof paraIdx === 'number') ? paraIdx : findFirstVisibleParaIdx();
    ttsChunkIdx = findChunkIdxForPara(ttsQueue, startPara);
    speakCurrentChunk();
  }

  function jumpTtsPara(delta) {
    if (ttsState === 'idle' || !ttsQueue.length) return;
    var curItem = ttsQueue[Math.min(ttsChunkIdx, ttsQueue.length - 1)];
    var curPara = curItem ? curItem.paraIdx : 0;
    var targetIdx = -1;
    if (delta > 0) {
      for (var i = ttsChunkIdx + 1; i < ttsQueue.length; i++) {
        if (ttsQueue[i].paraIdx > curPara) {
          targetIdx = i;
          break;
        }
      }
      if (targetIdx < 0) {
        if (state && state.next_cached_url) {
          ttsPendingAuto = (ttsState === 'playing');
          switchChapter('next');
        } else {
          showToast('已是本章最后一段');
        }
        return;
      }
    } else {
      var prevPara = -1;
      for (var j = ttsChunkIdx - 1; j >= 0; j--) {
        if (ttsQueue[j].paraIdx < curPara) {
          prevPara = ttsQueue[j].paraIdx;
          break;
        }
      }
      if (prevPara < 0) {
        if (ttsChunkIdx > 0) {
          targetIdx = 0;
        } else if (state && state.prev_cached_url) {
          ttsPendingAuto = (ttsState === 'playing');
          switchChapter('prev');
          return;
        } else {
          showToast('已是本章第一段');
          return;
        }
      } else {
        targetIdx = findChunkIdxForPara(ttsQueue, prevPara);
      }
    }
    ttsChunkIdx = targetIdx;
    if (ttsState === 'playing') {
      speakCurrentChunk();
    } else {
      setTtsHighlight(ttsQueue[ttsChunkIdx].el, true);
      updateTtsUi();
    }
  }

  function setTtsRate(newRate, notify) {
    settings.ttsRate = Math.max(0.7, Math.min(2.2, Math.round(newRate * 10) / 10));
    applySettings();
    saveSettings();
    if (ttsState === 'playing') {
      speakCurrentChunk();
    }
    if (notify) showToast('朗读语速 ' + settings.ttsRate.toFixed(1) + 'x');
  }

  if (ttsSupported()) {
    populateTtsVoices();
    try {
      if ('onvoiceschanged' in window.speechSynthesis) {
        window.speechSynthesis.onvoiceschanged = populateTtsVoices;
      }
    } catch (e) {}
  }

  if (elTtsVoiceSelect) {
    elTtsVoiceSelect.addEventListener('change', function() {
      settings.ttsVoice = elTtsVoiceSelect.value || '';
      saveSettings();
      if (ttsState === 'playing') {
        speakCurrentChunk();
      }
    });
  }

  function showToast(msg) {
    if (!elToast) return;
    elToast.textContent = msg;
    elToast.classList.add('show');
    if (toastTimer) clearTimeout(toastTimer);
    toastTimer = setTimeout(function() { elToast.classList.remove('show'); }, 1800);
  }

  function setBars(visible) {
    barsVisible = !!visible;
    elTopbar.classList.toggle('visible', barsVisible);
    elBottombar.classList.toggle('visible', barsVisible);
    if (!barsVisible) setSheet(false);
    if (barsVisible) updateLocalStats();
    updateTtsUi();
  }

  function setSheet(visible) {
    sheetVisible = !!visible;
    elSheet.classList.toggle('visible', sheetVisible);
    elSheet.setAttribute('aria-hidden', sheetVisible ? 'false' : 'true');
    if (sheetVisible) {
      updateLocalStats();
      populateTtsVoices();
    }
    updateTtsUi();
  }

  function cachePageHref(chUrl) {
    return '/cache?url=' + encodeURIComponent(chUrl);
  }

  function recordLastView() {
    if (!state || state.is_shell || !state.chapter_url) return;
    try {
      sessionStorage.setItem(SESS_KEY, '1');
      localStorage.setItem(LAST_KEY, JSON.stringify({
        type: 'cache',
        url: cachePageHref(state.chapter_url),
        bookKey: state.book_key,
        chapterTitle: state.chapter_title,
        ts: Date.now()
      }));
    } catch (e) {}
  }

  function loadScrollMap() {
    try {
      var raw = localStorage.getItem(SCROLL_KEY);
      var map = raw ? JSON.parse(raw) : {};
      return (map && typeof map === 'object') ? map : {};
    } catch (e) { return {}; }
  }

  function saveScrollPos(immediate) {
    if (!isReaderActive() || !state || state.is_shell || !state.chapter_url) return;
    var doSave = function() {
      try {
        var map = loadScrollMap();
        map[state.chapter_url] = { y: Math.max(0, Math.round(window.scrollY || 0)), ts: Date.now() };
        var keys = Object.keys(map);
        if (keys.length > 40) {
          keys.sort(function(a, b) { return (map[a].ts || 0) - (map[b].ts || 0); });
          for (var i = 0; i < keys.length - 40; i++) delete map[keys[i]];
        }
        localStorage.setItem(SCROLL_KEY, JSON.stringify(map));
      } catch (e) {}
    };
    if (immediate) {
      if (scrollSaveTimer) { clearTimeout(scrollSaveTimer); scrollSaveTimer = null; }
      doSave();
      return;
    }
    if (scrollSaveTimer) clearTimeout(scrollSaveTimer);
    scrollSaveTimer = setTimeout(doSave, 240);
  }

  function restoreInitialScroll() {
    if (!state || !state.chapter_url) return;
    var map = loadScrollMap();
    var rec = map[state.chapter_url];
    if (rec && rec.y > 40) {
      requestAnimationFrame(function() {
        window.scrollTo(0, rec.y);
      });
    }
  }

  function reportProgress(data) {
    if (!data || !data.book_key || !data.chapter_url) return;
    var store = window.NCR_OFFLINE;
    if (typeof navigator !== 'undefined' && navigator.onLine === false) {
      if (store) store.queueProgress(data.book_key, data.chapter_title, data.chapter_url);
      return;
    }
    var doFetch = store && store.fetchWithTimeout ? store.fetchWithTimeout : fetch;
    doFetch('/api/progress', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      keepalive: true,
      body: JSON.stringify({
        book_key: data.book_key,
        chapter_title: data.chapter_title,
        chapter_url: data.chapter_url
      })
    }, 4000).then(function(r) {
      if (!r || !r.ok) {
        if (store) store.queueProgress(data.book_key, data.chapter_title, data.chapter_url);
      } else if (store) {
        store.flushProgressQueue();
      }
    }).catch(function() {
      if (store) store.queueProgress(data.book_key, data.chapter_title, data.chapter_url);
    });
  }

  function setNavBtn(el, targetUrl, disabledText, enabledText) {
    if (!el) return;
    if (targetUrl) {
      el.setAttribute('href', cachePageHref(targetUrl));
      el.classList.remove('disabled');
      el.removeAttribute('aria-disabled');
      if (enabledText) el.textContent = enabledText;
    } else {
      el.setAttribute('href', '#');
      el.classList.add('disabled');
      el.setAttribute('aria-disabled', 'true');
      if (disabledText) el.textContent = disabledText;
    }
  }

  function updateLocalStats() {
    var store = window.NCR_OFFLINE;
    if (!store) return;
    store.getStats().then(function(st) {
      if (elLocalStat) elLocalStat.textContent = '共 ' + (st.total || 0) + ' 章';
    });
  }

  function updateAheadBadge(aheadCount) {
    if (!elCacheBadge) return;
    if (!state || state.is_shell || !state.chapter_url) {
      elCacheBadge.textContent = '';
      elCacheBadge.classList.remove('ready');
      return;
    }
    if (!state.next_cached_url) {
      elCacheBadge.textContent = '末章已缓存';
      elCacheBadge.classList.add('ready');
    } else if (aheadCount > 0) {
      elCacheBadge.textContent = '已预缓 ' + aheadCount + ' 章';
      elCacheBadge.classList.add('ready');
    } else {
      elCacheBadge.textContent = '仅本章';
      elCacheBadge.classList.remove('ready');
    }
  }

  function ensureAheadCached(forceToast) {
    var store = window.NCR_OFFLINE;
    if (!store || !state || state.is_shell || !state.chapter_url) return Promise.resolve();
    var targetAhead = settings.prefetchCount || 10;
    var myRunId = ++prefetchRunId;
    var anchorUrl = state.chapter_url;
    var fetchedCount = 0;

    function step() {
      if (myRunId !== prefetchRunId || !isReaderActive() || !state || state.chapter_url !== anchorUrl) {
        return Promise.resolve();
      }
      return store.countAhead(anchorUrl, targetAhead).then(function(info) {
        if (myRunId !== prefetchRunId || !isReaderActive()) return;
        updateAheadBadge(info.count);
        if (info.count >= targetAhead || !info.nextMissingUrl) {
          if (forceToast) {
            if (fetchedCount > 0) {
              showToast('已逐章预缓后续 ' + info.count + ' 章');
            } else {
              showToast(info.count > 0 ? ('后续 ' + info.count + ' 章已在本地缓存') : '已到缓存末章');
            }
          }
          return;
        }
        if (typeof navigator !== 'undefined' && navigator.onLine === false) {
          if (forceToast) showToast('当前离线，本地已预缓 ' + info.count + ' 章');
          return;
        }
        var nextUrl = info.nextMissingUrl;
        var apiUrl = '/api/cache?url=' + encodeURIComponent(nextUrl) + '&sync=0';
        return store.fetchWithTimeout(apiUrl, {}, 6000)
          .then(function(r) { return (r && r.ok) ? r.json() : null; })
          .then(function(ch) {
            if (myRunId !== prefetchRunId) return;
            if (!ch || !ch.ok || !ch.chapter_url) {
              if (forceToast) showToast('暂无更多可预缓章节');
              return;
            }
            fetchedCount++;
            if (prefetchCache.size >= 30) {
              var fk = prefetchCache.keys().next().value;
              prefetchCache.delete(fk);
            }
            prefetchCache.set(ch.chapter_url, ch);
            return store.saveChapters([ch]).then(function() {
              if (myRunId !== prefetchRunId) return;
              updateAheadBadge(info.count + 1);
              updateLocalStats();
              return new Promise(function(resolve) {
                setTimeout(function() {
                  step().then(resolve);
                }, 120);
              });
            });
          })
          .catch(function() {
            if (forceToast && myRunId === prefetchRunId) {
              showToast('网络不佳，已预缓 ' + info.count + ' 章');
            }
          });
      });
    }

    return step();
  }

  function renderChapter(data, opts) {
    opts = opts || {};
    var shouldContinueTts = ttsPendingAuto || ttsState === 'playing';
    ttsPendingAuto = false;
    if (ttsState !== 'idle') {
      ttsSessionId++;
      ttsCurrentUtterance = null;
      if (ttsSupported()) {
        try { window.speechSynthesis.cancel(); } catch (e) {}
      }
      setTtsHighlight(null, false);
    }

    state = data;
    document.title = data.chapter_title + ' - 离线阅读';
    elTopTitle.textContent = data.chapter_title;
    elBookName.textContent = data.book_title;
    elTitle.textContent = data.chapter_title;
    elOriginLink.setAttribute('href', data.chapter_url || '#');
    elFootToc.setAttribute('href', data.toc_href || '/?home=1');
    elBarToc.setAttribute('href', data.toc_href || '/?home=1');

    var frag = document.createDocumentFragment();
    (data.paragraphs || []).forEach(function(line) {
      var p = document.createElement('p');
      p.textContent = line;
      frag.appendChild(p);
    });
    elContent.innerHTML = '';
    elContent.appendChild(frag);
    elTailSpacer.style.height = '0px';

    setNavBtn(elFootPrev, data.prev_cached_url, '上一章', '上一章');
    setNavBtn(elBarPrev, data.prev_cached_url, '上一章', '上一章');
    setNavBtn(elFootNext, data.next_cached_url, '已到缓存末章', '下一章');
    setNavBtn(elBarNext, data.next_cached_url, '末章', '下一章');

    setBars(false);
    if (!opts.keepScroll) {
      window.scrollTo(0, 0);
    } else {
      restoreInitialScroll();
    }
    if (!embeddedMode && window.history && window.history.replaceState) {
      window.history.replaceState(null, '', cachePageHref(data.chapter_url));
    }
    recordLastView();
    if (!opts.keepScroll) saveScrollPos(true);
    if (window.NCR_OFFLINE) {
      window.NCR_OFFLINE.saveChapters([data]);
    }
    if (opts.reportRemote) {
      reportProgress(data);
    }
    ensureAheadCached(false);
    if (shouldContinueTts) {
      startTtsFrom(0);
    } else if (ttsState === 'paused') {
      stopTts();
    }
  }

  function renderOfflineUnavailable(msg) {
    stopTts();
    state = { is_shell: true };
    elTopTitle.textContent = '暂无本地缓存';
    elBookName.textContent = '离线模式';
    elTitle.textContent = '无法加载章节';
    elContent.innerHTML = '<div class="offline-empty">' + (msg || '当前网络异常，且本地暂未缓存该章节。请联网后打开一次书架或章节以完成本地缓存。') + '</div>';
    setNavBtn(elFootPrev, '', '上一章', '上一章');
    setNavBtn(elBarPrev, '', '上一章', '上一章');
    setNavBtn(elFootNext, '', '已到缓存末章', '下一章');
    setNavBtn(elBarNext, '', '末章', '下一章');
    setBars(true);
  }

  function switchChapter(dir) {
    if (loadingChapter || !state || state.is_shell) return;
    var targetUrl = dir === 'prev' ? state.prev_cached_url : state.next_cached_url;
    if (!targetUrl) {
      if (ttsPendingAuto) {
        stopTts(dir === 'prev' ? '已经是缓存首章' : '已朗读至缓存末章');
      } else {
        showToast(dir === 'prev' ? '已经是缓存首章' : '已到缓存末章');
      }
      return;
    }
    if (prefetchCache.has(targetUrl)) {
      var memCached = prefetchCache.get(targetUrl);
      prefetchCache.delete(targetUrl);
      renderChapter(memCached, { reportRemote: true });
      return;
    }
    var store = window.NCR_OFFLINE;
    var idbPromise = store ? store.getChapter(targetUrl) : Promise.resolve(null);
    idbPromise.then(function(localCh) {
      if (localCh && localCh.chapter_url) {
        renderChapter(localCh, { reportRemote: true });
        return;
      }
      if (typeof navigator !== 'undefined' && navigator.onLine === false) {
        if (ttsPendingAuto) {
          stopTts('当前离线，下一章尚未本地缓存');
        } else {
          showToast('当前离线，该章尚未本地缓存');
        }
        return;
      }
      loadingChapter = true;
      var singleUrl = '/api/cache?url=' + encodeURIComponent(targetUrl) + '&sync=1';
      var fetchFn = store && store.fetchWithTimeout ? store.fetchWithTimeout : fetch;
      fetchFn(singleUrl, {}, 6000)
        .then(function(r) {
          if (!r || !r.ok) throw new Error('HTTP ' + (r ? r.status : 0));
          return r.json();
        })
        .then(function(ch) {
          loadingChapter = false;
          if (ch && ch.ok && ch.chapter_url) {
            renderChapter(ch, { reportRemote: false });
          } else {
            if (ttsPendingAuto) stopTts('下一章加载失败，已停止听书');
            else showToast('章节加载失败，请稍后重试');
          }
        })
        .catch(function() {
          loadingChapter = false;
          if (ttsPendingAuto) stopTts('网络不佳，未能加载下一章');
          else showToast('网络不佳，未能加载下一章');
        });
    });
  }

  function collectTextLineRects() {
    var rects = [];
    if (!elContent || !document.createRange) return rects;
    var walker = document.createTreeWalker(elContent, NodeFilter.SHOW_TEXT, null);
    var node;
    var range = document.createRange();
    while ((node = walker.nextNode())) {
      if (!node.nodeValue || !node.nodeValue.trim()) continue;
      range.selectNodeContents(node);
      var list = range.getClientRects();
      for (var i = 0; i < list.length; i++) {
        var r = list[i];
        if (r.height > 4 && r.width > 1) {
          rects.push({ top: r.top, bottom: r.bottom });
        }
      }
    }
    rects.sort(function(a, b) { return a.top - b.top; });
    var merged = [];
    for (var j = 0; j < rects.length; j++) {
      var cur = rects[j];
      if (!merged.length || Math.abs(cur.top - merged[merged.length - 1].top) > 6) {
        merged.push({ top: cur.top, bottom: cur.bottom });
      } else {
        merged[merged.length - 1].bottom = Math.max(merged[merged.length - 1].bottom, cur.bottom);
      }
    }
    return merged;
  }

  function pageScroll(direction) {
    var h = window.innerHeight || document.documentElement.clientHeight || 640;
    var visibleTop = 18;
    var visibleBottom = h - 18;
    var lines = collectTextLineRects();
    var curScroll = window.scrollY || 0;
    var maxScroll = Math.max(0, (document.documentElement.scrollHeight || 0) - h);
    var nearBottom = curScroll >= maxScroll - 16;

    if (direction > 0) {
      if (nearBottom) {
        switchChapter('next');
        return;
      }
      var targetLine = null;
      for (var i = 0; i < lines.length; i++) {
        var r = lines[i];
        if (r.top < visibleBottom && r.bottom > visibleBottom - 2) {
          targetLine = r;
          break;
        }
      }
      if (!targetLine) {
        for (var k = lines.length - 1; k >= 0; k--) {
          var r2 = lines[k];
          if (r2.top >= visibleTop && r2.bottom <= visibleBottom + 2) {
            targetLine = r2;
            break;
          }
        }
      }
      var delta = targetLine
        ? Math.round(targetLine.top - visibleTop)
        : Math.round(visibleBottom - visibleTop - 24);
      if (delta <= 12) {
        window.scrollBy({ top: Math.max(60, Math.round(visibleBottom - visibleTop - 24)), behavior: 'smooth' });
        return;
      }
      var neededScroll = curScroll + delta;
      if (elTailSpacer && neededScroll > maxScroll) {
        var curH = parseFloat(elTailSpacer.style.height) || 0;
        elTailSpacer.style.height = Math.ceil(curH + (neededScroll - maxScroll)) + 'px';
      }
      window.scrollBy({ top: delta, behavior: 'smooth' });
    } else {
      if (curScroll <= 4) {
        switchChapter('prev');
        return;
      }
      var firstLine = null;
      for (var m = 0; m < lines.length; m++) {
        var r3 = lines[m];
        if (r3.top >= Math.max(0, visibleTop - 5) && r3.bottom <= visibleBottom + 2) {
          firstLine = r3;
          break;
        }
      }
      var deltaUp = firstLine
        ? -Math.round(visibleBottom - firstLine.bottom)
        : -Math.round(visibleBottom - visibleTop - 24);
      window.scrollBy({
        top: deltaUp < -12 ? deltaUp : -Math.round(visibleBottom - visibleTop - 24),
        behavior: 'smooth'
      });
    }
  }

  function openOfflineTarget(bookKey, chapterUrl) {
    var store = window.NCR_OFFLINE;
    document.body.classList.add('ncr-reader-active');
    applySettings();
    if (!store) {
      renderOfflineUnavailable();
      return Promise.resolve(false);
    }
    var lookup = chapterUrl
      ? store.getChapter(chapterUrl).then(function(ch) {
          return ch || (bookKey ? store.getLatestChapterForBook(bookKey) : null);
        })
      : (bookKey ? store.getLatestChapterForBook(bookKey) : Promise.resolve(null));

    return lookup.then(function(ch) {
      if (ch && ch.chapter_url) {
        renderChapter(ch, { keepScroll: true, reportRemote: true });
        showToast('正在阅读本地缓存章节');
        return true;
      }
      if (typeof navigator !== 'undefined' && navigator.onLine !== false && (chapterUrl || bookKey)) {
        var apiUrl = chapterUrl
          ? ('/api/cache?url=' + encodeURIComponent(chapterUrl) + '&sync=1')
          : '';
        if (apiUrl) {
          return store.fetchWithTimeout(apiUrl, {}, 6000)
            .then(function(r) { return (r && r.ok) ? r.json() : null; })
            .then(function(ch) {
              if (ch && ch.ok && ch.chapter_url) {
                renderChapter(ch, { keepScroll: true, reportRemote: false });
                return true;
              }
              renderOfflineUnavailable();
              return false;
            })
            .catch(function() {
              renderOfflineUnavailable();
              return false;
            });
        }
      }
      renderOfflineUnavailable();
      return false;
    });
  }

  function exitEmbeddedMode() {
    stopTts();
    prefetchRunId++;
    saveScrollPos(true);
    document.body.classList.remove('ncr-reader-active');
    setBars(false);
    var meta = document.getElementById('ncr-theme-color');
    if (meta) {
      var dark = window.matchMedia && window.matchMedia('(prefers-color-scheme: dark)').matches;
      meta.setAttribute('content', dark ? '#0f171a' : '#f4fbfc');
    }
    try { localStorage.setItem(LAST_KEY, JSON.stringify({ type: 'home', ts: Date.now() })); } catch (e) {}
    if (typeof window.__NCR_REFRESH_BOOKSHELF__ === 'function') {
      window.__NCR_REFRESH_BOOKSHELF__();
    }
  }

  document.addEventListener('click', function(e) {
    if (!isReaderActive()) return;
    var target = e.target;
    if (!target || !target.closest) return;

    if (embeddedMode && target.closest('#r-home-btn')) {
      e.preventDefault();
      exitEmbeddedMode();
      return;
    }

    var navEl = target.closest('[data-nav]');
    if (navEl) {
      e.preventDefault();
      if (!navEl.classList.contains('disabled')) {
        switchChapter(navEl.getAttribute('data-nav'));
      }
      return;
    }

    if (target.closest('#r-bar-tts')) {
      if (ttsState === 'idle') {
        setBars(false);
        startTtsFrom();
      } else if (ttsState === 'playing') {
        pauseTts();
      } else {
        speakCurrentChunk();
      }
      return;
    }
    if (target.closest('#r-tts-toggle')) {
      if (ttsState === 'playing') {
        pauseTts();
      } else if (ttsState === 'paused') {
        speakCurrentChunk();
      } else {
        startTtsFrom();
      }
      return;
    }
    if (target.closest('#r-tts-prev')) {
      jumpTtsPara(-1);
      return;
    }
    if (target.closest('#r-tts-next')) {
      jumpTtsPara(1);
      return;
    }
    if (target.closest('#r-tts-rate-quick')) {
      var curR = Number((settings.ttsRate || 1.0).toFixed(1));
      var rIdx = TTS_QUICK_RATES.indexOf(curR);
      var nextR = TTS_QUICK_RATES[(rIdx + 1) % TTS_QUICK_RATES.length];
      setTtsRate(nextR, true);
      return;
    }
    if (target.closest('#r-tts-sleep-pill')) {
      setBars(true);
      setSheet(true);
      return;
    }
    if (target.closest('#r-tts-stop')) {
      stopTts('已停止听书');
      return;
    }
    if (target.closest('#r-tts-rate-dec')) {
      setTtsRate((settings.ttsRate || 1.0) - 0.1, false);
      return;
    }
    if (target.closest('#r-tts-rate-inc')) {
      setTtsRate((settings.ttsRate || 1.0) + 0.1, false);
      return;
    }
    var sleepBtn = target.closest('[data-set-sleep]');
    if (sleepBtn) {
      var sm = sleepBtn.getAttribute('data-set-sleep') || '0';
      setSleepTimer(sm);
      showToast(sm === '0' ? '已关闭定时停止' : (sm === 'chapter' ? '已设为本章末停止' : ('已设为 ' + sm + ' 分钟后停止')));
      return;
    }

    if (target.closest('#r-bar-settings')) {
      setSheet(!sheetVisible);
      return;
    }
    if (target.closest('#r-sheet-close')) {
      setSheet(false);
      return;
    }

    var themeBtn = target.closest('[data-set-theme]');
    if (themeBtn) {
      settings.theme = themeBtn.getAttribute('data-set-theme');
      applySettings();
      saveSettings();
      return;
    }
    var fontBtn = target.closest('[data-set-font]');
    if (fontBtn) {
      settings.fontFamily = fontBtn.getAttribute('data-set-font');
      applySettings();
      saveSettings();
      return;
    }
    var preBtn = target.closest('[data-set-prefetch]');
    if (preBtn) {
      settings.prefetchCount = Number(preBtn.getAttribute('data-set-prefetch')) || 10;
      applySettings();
      saveSettings();
      ensureAheadCached(true);
      return;
    }
    if (target.closest('#r-cache-now')) {
      ensureAheadCached(true);
      return;
    }
    if (target.closest('#r-cache-clear')) {
      if (window.NCR_OFFLINE) {
        prefetchRunId++;
        window.NCR_OFFLINE.clearLocalCache().then(function() {
          prefetchCache.clear();
          updateAheadBadge(0);
          updateLocalStats();
          showToast('已清空本地章节缓存');
        });
      }
      return;
    }
    if (target.closest('#r-fs-dec')) {
      settings.fontSize = Math.max(15, settings.fontSize - 1);
      applySettings();
      saveSettings();
      return;
    }
    if (target.closest('#r-fs-inc')) {
      settings.fontSize = Math.min(28, settings.fontSize + 1);
      applySettings();
      saveSettings();
      return;
    }
    if (target.closest('#r-tap-toggle')) {
      settings.tapToPage = !settings.tapToPage;
      applySettings();
      saveSettings();
      return;
    }

    if (target.closest('#r-topbar, #r-bottombar, #r-sheet, #r-tts-dock, a, button, input, select')) {
      return;
    }

    var sel = window.getSelection ? window.getSelection().toString() : '';
    if (sel && sel.trim().length > 0) return;

    if (sheetVisible) {
      setSheet(false);
      setBars(false);
      return;
    }
    if (barsVisible) {
      setBars(false);
      return;
    }

    var h = window.innerHeight || document.documentElement.clientHeight || 640;
    var ratio = e.clientY / Math.max(1, h);
    if (!settings.tapToPage) {
      setBars(true);
      return;
    }
    if (ratio < 0.30) {
      pageScroll(-1);
    } else if (ratio <= 0.50) {
      setBars(true);
    } else {
      pageScroll(1);
    }
  });

  document.addEventListener('dblclick', function(e) {
    if (!isReaderActive() || ttsState === 'idle') return;
    var p = e.target && e.target.closest ? e.target.closest('#r-content p') : null;
    if (!p || !elContent) return;
    var paras = elContent.querySelectorAll('p');
    for (var i = 0; i < paras.length; i++) {
      if (paras[i] === p) {
        startTtsFrom(i + 1);
        showToast('已从该段开始朗读');
        return;
      }
    }
  });

  window.addEventListener('scroll', function() {
    saveScrollPos(false);
  }, { passive: true });

  window.addEventListener('pagehide', function() {
    stopTts();
    saveScrollPos(true);
    recordLastView();
  });

  document.addEventListener('visibilitychange', function() {
    if (document.visibilityState === 'hidden') {
      saveScrollPos(true);
      recordLastView();
    } else if (document.visibilityState === 'visible' && isReaderActive()) {
      ensureAheadCached(false);
      if (ttsState === 'playing') acquireWakeLock();
    }
  });

  window.NCR_READER = {
    openOfflineTarget: openOfflineTarget,
    ensureAheadCached: ensureAheadCached,
    startTtsFrom: startTtsFrom,
    stopTts: stopTts,
    ttsCleanText: ttsCleanText,
    ttsSplitText: ttsSplitText
  };

  applySettings();
  if (!embeddedMode) {
    var qsParams = new URLSearchParams(window.location.search || '');
    var qUrl = qsParams.get('url') || '';
    var qKey = qsParams.get('key') || '';
    if (state && !state.is_shell && (!qUrl || qUrl === state.chapter_url)) {
      recordLastView();
      restoreInitialScroll();
      if (window.NCR_OFFLINE) window.NCR_OFFLINE.saveChapters([state]);
      ensureAheadCached(false);
    } else {
      // 由 Service Worker 返回的 /cache-shell 或跨章离线唤醒
      var targetUrl = qUrl;
      var targetKey = qKey;
      if (!targetUrl && !targetKey) {
        try {
          var lastRaw = localStorage.getItem(LAST_KEY);
          var lastObj = lastRaw ? JSON.parse(lastRaw) : null;
          if (lastObj) {
            targetKey = lastObj.bookKey || '';
            if (lastObj.url && lastObj.url.indexOf('url=') >= 0) {
              targetUrl = new URLSearchParams(lastObj.url.split('?')[1] || '').get('url') || '';
            }
          }
        } catch (e) {}
      }
      openOfflineTarget(targetKey, targetUrl);
    }
  }
})();
